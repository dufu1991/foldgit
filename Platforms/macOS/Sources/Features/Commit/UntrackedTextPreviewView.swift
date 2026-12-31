import AppKit
import FoldGitCore
import SwiftUI

struct UntrackedTextPreviewView: View {
    private static let maxLines = 200
    private static let maxBytes = 64 * 1024

    @Environment(\.folder) private var directory
    @Environment(\.openWorkspaceFile) private var openWorkspaceFile
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.diffViewportWidth) private var listViewportWidth
    @Environment(\.diffFileRefreshID) private var refreshID
    @AppStorage(PreferenceKey.codeFontSize.rawValue) private var fontSize = AppPreferences.defaultCodeFontSize
    @AppStorage(PreferenceKey.wrapLongLines.rawValue) private var wraps = false
    @State private var viewportWidth: CGFloat = 0
    let path: String

    @State private var state: PreviewState = .loading
    @State private var loadedKey: LoadedKey?

    private struct LoadedKey: Equatable {
        let url: URL
        let metadata: FileContentMetadata
        let isDark: Bool
    }

    private enum PreviewState {
        case loading
        case lines(cells: [SideBySideDiff.Cell], syntax: [[SyntaxColorSpan]?], truncated: Bool)
        case empty
        case note(LocalizedStringResource)
    }

    private var availableWidth: CGFloat { listViewportWidth > 0 ? listViewportWidth : viewportWidth }

    var body: some View {
        Group {
            switch state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading Preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
                .padding(.leading, 24)
            case let .lines(cells, syntax, truncated):
                let rows = cells.map { SideBySideDiff.Row(old: nil, new: $0) }
                let layout = DiffCodeLayout(rows: rows, columnWidth: max(120, availableWidth), fontSize: fontSize, wraps: wraps)
                VStack(alignment: .leading, spacing: 6) {
                    DiffCodeColumn(cells: cells.map(Optional.some), layout: layout,
                                   lineCounts: layout.newLineCounts, syntax: syntax, syntaxPrefixLength: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: layout.height + 8 + (wraps ? 0 : 16))
                    if truncated {
                        HStack(spacing: 8) {
                            Text("Preview truncated to first \(Self.maxLines) lines.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let openWorkspaceFile {
                                Button("View Full File") {
                                    _ = openWorkspaceFile(path, line: 1)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }
                        }
                        .padding(.leading, 4)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 12)
            case .empty:
                Text("Empty File")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    .padding(.leading, 24)
            case .note(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    .padding(.leading, 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            if listViewportWidth == 0 { viewportWidth = $0 }
        }
        .task(id: PreviewTaskKey(directory: directory, path: path, isDark: colorScheme == .dark, refreshID: refreshID)) {
            await loadPreview()
        }
    }

    private struct PreviewTaskKey: Hashable {
        let directory: URL?
        let path: String
        let isDark: Bool
        let refreshID: Int
    }

    private func loadPreview() async {
        guard let directory else { return }
        let fileURL = directory.appendingPathComponent(path)
        let dark = colorScheme == .dark
        do {
            let metadata = try await Task.detached(priority: .userInitiated) {
                try FileContentReader.inspect(fileURL)
            }.value
            try Task.checkCancellation()
            let key = LoadedKey(url: fileURL, metadata: metadata, isDark: dark)
            if loadedKey == key { return }
            let snapshot = try await Task.detached(priority: .userInitiated) {
                try FileContentReader.read(fileURL, allowLarge: false)
            }.value
            try Task.checkCancellation()
            let resolvedKey = LoadedKey(url: fileURL, metadata: snapshot.metadata, isDark: dark)
            switch snapshot.content {
            case let .text(source, plain, _):
                guard !source.isEmpty else {
                    loadedKey = resolvedKey
                    state = .empty
                    return
                }
                let (slice, truncated) = Self.truncate(source)
                let spans: [SyntaxColorSpan]
                if plain {
                    spans = []
                } else {
                    spans = (try? await FileSyntaxHighlighter.shared.spans(in: slice, path: path, isDark: dark)) ?? []
                }
                try Task.checkCancellation()
                let preview = Self.buildPreview(from: slice, spans: spans)
                loadedKey = resolvedKey
                state = .lines(cells: preview.cells, syntax: preview.syntax, truncated: truncated)
            case .requiresLoad:
                loadedKey = resolvedKey
                state = .note("File is too large for inline preview.")
            case .image:
                loadedKey = resolvedKey
                state = .note("Image file.")
            case .unavailable:
                loadedKey = resolvedKey
                state = .note("Binary or non-regular file cannot be previewed.")
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadedKey = nil
            state = .note("Unable to read file preview.")
        }
    }

    private static func truncate(_ text: String) -> (String, Bool) {
        var result = ""
        result.reserveCapacity(min(text.utf8.count, maxBytes))
        var lineCount = 0
        var utf8Count = 0
        var truncated = false
        var index = text.startIndex
        while index < text.endIndex {
            let nextNewline = text[index...].firstIndex(of: "\n") ?? text.endIndex
            let segmentEnd = nextNewline < text.endIndex ? text.index(after: nextNewline) : text.endIndex
            let segment = text[index..<segmentEnd]
            let segBytes = segment.utf8.count
            if lineCount >= maxLines || (utf8Count > 0 && utf8Count + segBytes > maxBytes) {
                truncated = true
                break
            }
            if segBytes > maxBytes {
                let prefix = String(segment.utf8.prefix(maxBytes)) ?? String(segment.prefix(4096))
                result.append(prefix)
                truncated = true
                break
            }
            result.append(contentsOf: segment)
            utf8Count += segBytes
            lineCount += 1
            index = segmentEnd
        }
        return (result, truncated)
    }

    static func buildPreview(from source: String, spans: [SyntaxColorSpan]) -> (cells: [SideBySideDiff.Cell], syntax: [[SyntaxColorSpan]?]) {
        let nsSource = source as NSString
        var lineRanges: [NSRange] = []
        var offset = 0
        while offset < nsSource.length {
            var lineEnd = 0
            var contentsEnd = 0
            nsSource.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            lineRanges.append(NSRange(location: offset, length: max(0, contentsEnd - offset)))
            offset = lineEnd
        }

        var cells: [SideBySideDiff.Cell] = []
        cells.reserveCapacity(lineRanges.count)
        var lineSyntax: [[SyntaxColorSpan]?] = []
        lineSyntax.reserveCapacity(lineRanges.count)

        var spanIndex = 0
        for (index, lineRange) in lineRanges.enumerated() {
            let lineText = nsSource.substring(with: lineRange)
            cells.append(SideBySideDiff.Cell(text: "+" + lineText, lineNumber: index + 1, kind: .added))

            let lineEnd = lineRange.location + lineRange.length
            while spanIndex < spans.count && spans[spanIndex].range.location + spans[spanIndex].range.length <= lineRange.location {
                spanIndex += 1
            }
            var rowSpans: [SyntaxColorSpan] = []
            var scan = spanIndex
            while scan < spans.count && spans[scan].range.location < lineEnd {
                let span = spans[scan]
                let clippedStart = max(lineRange.location, span.range.location)
                let clippedEnd = min(lineEnd, span.range.location + span.range.length)
                if clippedEnd > clippedStart {
                    rowSpans.append(SyntaxColorSpan(
                        range: NSRange(location: clippedStart - lineRange.location, length: clippedEnd - clippedStart),
                        rgb: span.rgb
                    ))
                }
                scan += 1
            }
            lineSyntax.append(rowSpans.isEmpty ? nil : rowSpans)
        }
        return (cells, lineSyntax)
    }
}
