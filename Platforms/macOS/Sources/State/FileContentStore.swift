import Foundation
import Observation

struct FileContentDocument: Sendable {
    enum Notice: Equatable, Sendable {
        case alternateEncoding(FileTextEncoding, shownBytes: Int64, totalBytes: Int64, truncated: Bool)
        case truncatedPreview(shownBytes: Int64, totalBytes: Int64)
        case forcedText(shownBytes: Int64, totalBytes: Int64, truncated: Bool)
    }

    let id = UUID()
    let text: String
    let plain: Bool
    var layout = FileContentLayout(lineCount: 1, maximumColumns: 0)
    var notice: Notice? = nil
}

@MainActor
@Observable final class FileContentStore {
    enum State {
        case idle, loading, requiresLoad, missing
        case text(FileContentDocument)
        case hex(FileHexDocument)
        case image(DiffImage)
        case unavailable(FileContentRestriction)
        case failed(String)
    }

    private enum ViewOverride: Equatable {
        case allowLarge
        case encoding(FileTextEncoding)
        case prefixPreview
        case forcedText
        case hex(offset: Int64)
    }

    typealias Reader = @Sendable (URL, Bool) async throws -> FileContentSnapshot
    private(set) var state = State.idle
    private(set) var metadata: FileContentMetadata?
    private(set) var url: URL?
    private(set) var directory: URL?
    private(set) var unavailableDetails: FileUnavailableDetails?
    private(set) var decodingErrorMessage: String?
    @ObservationIgnored private(set) var readTask: Task<Void, Never>?
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private var viewOverride: ViewOverride?
    // Only small, automatically opened text documents qualify. Recheck the
    // file identity and timestamps off the main actor before every reuse.
    private struct RecentDocument {
        let url: URL
        let metadata: FileContentMetadata
        let document: FileContentDocument
    }
    @ObservationIgnored private var recent: [RecentDocument] = []
    private var generation = 0
    private var refreshGeneration = 0

    init(reader: @escaping Reader = { url, allowLarge in
        let task = Task.detached(priority: .userInitiated) {
            try FileContentReader.read(url, allowLarge: allowLarge)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }) {
        self.reader = reader
    }

    func previewKind(for path: String) -> PreviewDocumentKind? {
        guard case let .text(document) = state, !document.plain, document.notice == nil, !document.text.isEmpty else { return nil }
        return PreviewDocumentKind(path: path)
    }

    func show(directory: URL, path: String?) {
        let selected = path.map { directory.appendingPathComponent($0) }
        guard selected != url || (selected != nil && self.directory != directory) else { return }
        resetSelection()
        self.directory = selected != nil ? directory : nil
        url = selected
        if selected != nil { load() }
    }

    func hide() {
        recent.removeAll()
        resetSelection()
    }

    private func resetSelection() {
        generation += 1
        refreshGeneration += 1
        readTask?.cancel()
        refreshTask?.cancel()
        readTask = nil
        refreshTask = nil
        url = nil
        directory = nil
        metadata = nil
        unavailableDetails = nil
        decodingErrorMessage = nil
        viewOverride = nil
        state = .idle
    }

    func load(allowLarge: Bool = false) {
        guard let url else { return }
        let repoDirectory = directory
        readTask?.cancel()
        generation += 1
        let request = generation
        viewOverride = allowLarge ? .allowLarge : nil
        decodingErrorMessage = nil
        unavailableDetails = nil
        state = .loading
        readTask = Task {
            do {
                if !allowLarge, let cached = recent.first(where: { $0.url == url }) {
                    let fingerprint = try await Task.detached(priority: .userInitiated) {
                        try FileContentReader.inspect(url)
                    }.value
                    try Task.checkCancellation()
                    guard request == generation else { return }
                    recent.removeAll { $0.url == url }
                    if fingerprint == cached.metadata {
                        recent.append(cached)
                        metadata = fingerprint
                        unavailableDetails = nil
                        state = .text(cached.document)
                        return
                    }
                }
                let snapshot = try await reader(url, allowLarge)
                try Task.checkCancellation()
                guard request == generation else { return }
                metadata = snapshot.metadata
                switch snapshot.content {
                case .text(let source, let plain, let layout):
                    unavailableDetails = nil
                    let document = FileContentDocument(text: source, plain: plain, layout: layout)
                    if !plain && snapshot.metadata.size <= 256 * 1_024 {
                        recent.removeAll { $0.url == url }
                        recent.append(RecentDocument(url: url, metadata: snapshot.metadata, document: document))
                        if recent.count > 4 { recent.removeFirst() }
                    }
                    state = .text(document)
                case .image(let image):
                    unavailableDetails = nil
                    state = .image(image)
                case .requiresLoad:
                    let details = await inspectDetails(url: url, directory: repoDirectory, metadata: snapshot.metadata)
                    try Task.checkCancellation()
                    guard request == generation else { return }
                    unavailableDetails = details
                    state = .requiresLoad
                case .unavailable(let restriction):
                    let details = await inspectDetails(url: url, directory: repoDirectory, metadata: snapshot.metadata)
                    try Task.checkCancellation()
                    guard request == generation else { return }
                    unavailableDetails = details
                    state = .unavailable(restriction)
                }
            } catch {
                guard !Task.isCancelled, request == generation else { return }
                unavailableDetails = nil
                receive(error)
            }
        }
    }

    func loadWithEncoding(_ encoding: FileTextEncoding) {
        guard let url else { return }
        readTask?.cancel()
        generation += 1
        let request = generation
        decodingErrorMessage = nil
        let previousState = state
        if case .unavailable = previousState {
            // Keep the unavailable screen visible until decoding completes or fails.
        } else if case .text = previousState {
            // Keep the current text visible while switching encodings.
        } else {
            state = .loading
        }
        readTask = Task {
            do {
                let task = Task.detached(priority: .userInitiated) {
                    try FileContentReader.readWithEncoding(url, encoding: encoding)
                }
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard request == generation else { return }
                guard let result else {
                    decodingErrorMessage = String(localized: "Could not decode this file using \(encoding.displayName).")
                    if case .loading = state { state = previousState }
                    return
                }
                metadata = result.metadata
                viewOverride = .encoding(encoding)
                decodingErrorMessage = nil
                state = .text(FileContentDocument(
                    text: result.text,
                    plain: result.plain,
                    layout: result.layout,
                    notice: .alternateEncoding(encoding, shownBytes: result.shownBytes, totalBytes: result.metadata.size, truncated: result.truncated)
                ))
            } catch {
                guard !Task.isCancelled, request == generation else { return }
                receive(error)
            }
        }
    }

    func loadPrefixPreview() {
        guard let url else { return }
        readTask?.cancel()
        generation += 1
        let request = generation
        decodingErrorMessage = nil
        state = .loading
        readTask = Task {
            do {
                let task = Task.detached(priority: .userInitiated) {
                    try FileContentReader.readPrefixPreview(url)
                }
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard request == generation else { return }
                metadata = result.metadata
                viewOverride = .prefixPreview
                state = .text(FileContentDocument(
                    text: result.text,
                    plain: true,
                    layout: result.layout,
                    notice: .truncatedPreview(shownBytes: result.shownBytes, totalBytes: result.metadata.size)
                ))
            } catch {
                guard !Task.isCancelled, request == generation else { return }
                receive(error)
            }
        }
    }

    func loadForcedText() {
        guard let url else { return }
        readTask?.cancel()
        generation += 1
        let request = generation
        decodingErrorMessage = nil
        state = .loading
        readTask = Task {
            do {
                let task = Task.detached(priority: .userInitiated) {
                    try FileContentReader.readForcedText(url)
                }
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard request == generation else { return }
                metadata = result.metadata
                viewOverride = .forcedText
                state = .text(FileContentDocument(
                    text: result.text,
                    plain: true,
                    layout: result.layout,
                    notice: .forcedText(shownBytes: result.shownBytes, totalBytes: result.metadata.size, truncated: result.truncated)
                ))
            } catch {
                guard !Task.isCancelled, request == generation else { return }
                receive(error)
            }
        }
    }

    func loadHex(offset: Int64 = 0) {
        guard let url else { return }
        readTask?.cancel()
        generation += 1
        let request = generation
        decodingErrorMessage = nil
        // Keep the current hex page visible during pagination to avoid flashing a spinner.
        if case .hex = state {
        } else {
            state = .loading
        }
        readTask = Task {
            do {
                let task = Task.detached(priority: .userInitiated) {
                    try FileHexReader.readPage(url: url, offset: offset)
                }
                let (fileMetadata, document) = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard request == generation else { return }
                metadata = fileMetadata
                viewOverride = .hex(offset: document.pageOffset)
                state = .hex(document)
            } catch {
                guard !Task.isCancelled, request == generation else { return }
                receive(error)
            }
        }
    }

    func returnToOverview() {
        viewOverride = nil
        decodingErrorMessage = nil
        load(allowLarge: false)
    }

    /// Repository events inspect only the selected file, without rereading unchanged content.
    func refresh() {
        guard let url else { return }
        refreshTask?.cancel()
        refreshGeneration += 1
        let request = refreshGeneration
        refreshTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(150))
                let task = Task.detached(priority: .utility) { try FileContentReader.inspect(url) }
                let current = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard request == refreshGeneration else { return }
                if current != metadata {
                    // An initial load already owns this snapshot; avoid restarting it on focus events.
                    if metadata == nil, case .loading = state { return }
                    switch viewOverride {
                    case nil: load()
                    case .allowLarge: load(allowLarge: true)
                    case .encoding(let encoding): loadWithEncoding(encoding)
                    case .prefixPreview: loadPrefixPreview()
                    case .forcedText: loadForcedText()
                    case .hex(let offset): loadHex(offset: offset)
                    }
                }
            } catch {
                guard !Task.isCancelled, request == refreshGeneration else { return }
                generation += 1
                readTask?.cancel()
                metadata = nil
                unavailableDetails = nil
                receive(error)
            }
        }
    }

    private func inspectDetails(url: URL, directory: URL?, metadata: FileContentMetadata) async -> FileUnavailableDetails {
        let task = Task.detached(priority: .utility) {
            FileContentReader.inspectUnavailableDetails(url: url, directory: directory, metadata: metadata)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func receive(_ error: any Error) {
        let failure = error as NSError
        if (failure.domain == NSPOSIXErrorDomain && [ENOENT, ENOTDIR].contains(Int32(failure.code)))
            || (failure.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(failure.code)) {
            state = .missing
        } else {
            state = .failed(error.localizedDescription)
        }
    }
}
