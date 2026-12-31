import Darwin
import Foundation
import FoldGitCore
import UniformTypeIdentifiers

struct FileContentMetadata: Equatable, Sendable {
    let size: Int64
    let device: Int32
    let inode: UInt64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int
    let isRegularFile: Bool
    let isSymbolicLink: Bool
    let isDirectory: Bool

    init(_ info: stat) {
        size = info.st_size
        device = info.st_dev
        inode = info.st_ino
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
        let mode = info.st_mode & S_IFMT
        isRegularFile = mode == S_IFREG
        isSymbolicLink = mode == S_IFLNK
        isDirectory = mode == S_IFDIR
    }
}

enum FileTextEncoding: String, CaseIterable, Identifiable, Hashable, Sendable {
    case utf8
    case gb18030
    case utf16LE
    case utf16BE
    case shiftJIS
    case eucKR
    case windows1252
    case isoLatin1

    var id: Self { self }

    static var alternateCases: [FileTextEncoding] {
        allCases.filter { $0 != .utf8 }
    }

    var displayName: String {
        switch self {
        case .utf8: "UTF-8"
        case .gb18030: "GB18030 (GBK)"
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .shiftJIS: "Shift-JIS"
        case .eucKR: "EUC-KR"
        case .windows1252: "Windows-1252"
        case .isoLatin1: "ISO-8859-1"
        }
    }

    var stringEncoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .gb18030:
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        case .utf16LE: .utf16LittleEndian
        case .utf16BE: .utf16BigEndian
        case .shiftJIS: .shiftJIS
        case .eucKR:
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)))
        case .windows1252: .windowsCP1252
        case .isoLatin1: .isoLatin1
        }
    }
}

struct FileUnavailableDetails: Equatable, Sendable {
    let fileSize: Int64
    let typeDescription: String?
    let symlinkTarget: String?
    let resolvedInRepoPath: String?
    let targetExists: Bool
    let targetIsDirectory: Bool
    let supportsQuickLook: Bool
}

struct FallbackTextResult: Sendable {
    let metadata: FileContentMetadata
    let text: String
    let plain: Bool
    let layout: FileContentLayout
    let shownBytes: Int64
    let truncated: Bool
}

enum FileContentRestriction: Equatable, Sendable {
    case tooLarge, imageTooLarge, tooManyLines, lineTooLong, binary, encoding, notRegular
}

struct FileContentLayout: Sendable {
    let lineCount: Int
    let maximumColumns: Int
    var lineStarts: [Int] = [0]
}

struct FileContentSnapshot: Sendable {
    enum Content: Sendable {
        case text(String, plain: Bool, layout: FileContentLayout = .init(lineCount: 1, maximumColumns: 0))
        case image(DiffImage)
        case requiresLoad
        case unavailable(FileContentRestriction)
    }

    let metadata: FileContentMetadata
    let content: Content
}

enum FileContentReader {
    static let automaticLimit = 1_024 * 1_024
    static let maximumBytes = 10 * 1_024 * 1_024
    static let maximumLines = 100_000
    static let maximumLineLength = 20_000
    static let sniffLimit = 8_192
    static let prefixPreviewBytes = 256 * 1_024
    static let prefixPreviewLines = 5_000
    static let prefixPreviewLineLength = 16_000

    static func inspect(_ url: URL) throws -> FileContentMetadata {
        try Task.checkCancellation()
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { Darwin.lstat($0!, &info) }
        guard result == 0 else { throw posixError() }
        return FileContentMetadata(info)
    }

    static func inspectUnavailableDetails(url: URL, directory: URL?, metadata: FileContentMetadata) -> FileUnavailableDetails {
        if metadata.isSymbolicLink {
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
            let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
            var targetInfo = stat()
            let statOK = resolvedURL.withUnsafeFileSystemRepresentation { Darwin.lstat($0!, &targetInfo) } == 0
            let targetMode = targetInfo.st_mode & S_IFMT
            // On macOS, resolvingSymlinksInPath() returns the symlink itself when the target is missing.
            let exists = statOK && targetMode != S_IFLNK
            let targetIsDirectory = exists && targetMode == S_IFDIR
            let targetIsRegular = exists && targetMode == S_IFREG
            var inRepoPath: String?
            if targetIsRegular, let directory {
                let repoRoot = directory.resolvingSymlinksInPath().standardizedFileURL
                let rootPrefix = repoRoot.path.hasSuffix("/") ? repoRoot.path : repoRoot.path + "/"
                if resolvedURL.path.hasPrefix(rootPrefix) {
                    inRepoPath = String(resolvedURL.path.dropFirst(rootPrefix.count))
                }
            }
            return FileUnavailableDetails(
                fileSize: metadata.size,
                typeDescription: nil,
                symlinkTarget: target,
                resolvedInRepoPath: inRepoPath,
                targetExists: exists,
                targetIsDirectory: targetIsDirectory,
                supportsQuickLook: targetIsRegular
            )
        }
        if metadata.isRegularFile {
            let extType = UTType(filenameExtension: url.pathExtension)?.localizedDescription
            let resourceType = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.localizedDescription
            let description = (extType?.isEmpty == false ? extType : nil) ?? (resourceType?.isEmpty == false ? resourceType : nil)
            return FileUnavailableDetails(
                fileSize: metadata.size,
                typeDescription: description,
                symlinkTarget: nil,
                resolvedInRepoPath: nil,
                targetExists: true,
                targetIsDirectory: false,
                supportsQuickLook: true
            )
        }
        return FileUnavailableDetails(
            fileSize: metadata.size,
            typeDescription: nil,
            symlinkTarget: nil,
            resolvedInRepoPath: nil,
            targetExists: metadata.isDirectory,
            targetIsDirectory: metadata.isDirectory,
            supportsQuickLook: false
        )
    }

    static func read(_ url: URL, allowLarge: Bool, animatesImages: Bool = false) throws -> FileContentSnapshot {
        let initial = try inspect(url)
        guard initial.isRegularFile else {
            return FileContentSnapshot(metadata: initial, content: .unavailable(.notRegular))
        }
        let isImage = DiffImage.supports(path: url.path)
        let maximumReadBytes = isImage ? GitRuntime.outputLimit : maximumBytes
        if !isImage && (initial.size > maximumBytes || (initial.size > automaticLimit && !allowLarge)) {
            let (metadata, sample, truncated) = try readPrefixBytes(url, maxBytes: sniffLimit)
            guard metadata.isRegularFile else {
                return FileContentSnapshot(metadata: metadata, content: .unavailable(.notRegular))
            }
            if let restriction = try sniffSample(sample, isCut: truncated) {
                if restriction == .binary {
                    return FileContentSnapshot(metadata: metadata, content: .unavailable(.binary))
                }
                if restriction == .encoding && metadata.size <= maximumBytes && !allowLarge {
                    return FileContentSnapshot(metadata: metadata, content: .unavailable(.encoding))
                }
            }
            if metadata.size > maximumBytes {
                return FileContentSnapshot(metadata: metadata, content: .unavailable(.tooLarge))
            }
            if metadata.size > automaticLimit && !allowLarge {
                return FileContentSnapshot(metadata: metadata, content: .requiresLoad)
            }
        }
        guard initial.size <= maximumReadBytes else {
            return FileContentSnapshot(metadata: initial, content: .unavailable(isImage ? .imageTooLarge : .tooLarge))
        }
        guard isImage || initial.size <= automaticLimit || allowLarge else {
            return FileContentSnapshot(metadata: initial, content: .requiresLoad)
        }

        // Never follow links or block on a special file if it replaces the selected file mid-read.
        let descriptor = url.withUnsafeFileSystemRepresentation {
            Darwin.open($0!, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw posixError() }
        let metadata = FileContentMetadata(info)
        guard metadata.isRegularFile else {
            return FileContentSnapshot(metadata: metadata, content: .unavailable(.notRegular))
        }
        let limit = isImage || allowLarge ? maximumReadBytes : automaticLimit
        var data = Data()
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: min(64 * 1_024, limit + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > limit {
                guard fstat(descriptor, &info) == 0 else { throw posixError() }
                let current = FileContentMetadata(info)
                return FileContentSnapshot(metadata: current, content:
                    isImage || allowLarge || current.size > maximumReadBytes
                        ? .unavailable(isImage ? .imageTooLarge : .tooLarge) : .requiresLoad)
            }
        }
        try Task.checkCancellation()
        guard fstat(descriptor, &info) == 0 else { throw posixError() }
        guard FileContentMetadata(info) == metadata else {
            throw CocoaError(.fileReadUnknown)
        }
        let content: FileContentSnapshot.Content
        if isImage {
            content = .image(try DiffImage.decode(data, animates: animatesImages))
        } else {
            content = try decode(data, plain: data.count > automaticLimit)
        }
        return FileContentSnapshot(metadata: metadata, content: content)
    }

    static func readWithEncoding(_ url: URL, encoding: FileTextEncoding) throws -> FallbackTextResult? {
        let initial = try inspect(url)
        guard initial.isRegularFile else { return nil }
        let cap = initial.size > maximumBytes ? prefixPreviewBytes : maximumBytes
        let (metadata, data, byteTruncated) = try readPrefixBytes(url, maxBytes: cap)
        guard metadata.isRegularFile else { return nil }

        let decoded: String?
        switch encoding {
        case .utf8:
            let stripped = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
            let trimmed = byteTruncated ? trimIncompleteUTF8Suffix(stripped) : stripped
            decoded = String(data: trimmed, encoding: .utf8)
        case .utf16LE:
            let stripped = data.starts(with: [0xFF, 0xFE]) ? data.dropFirst(2) : data[...]
            let payload = byteTruncated ? trimUTF16CutSuffix(stripped, littleEndian: true) : stripped
            decoded = try strictUTF16(payload, littleEndian: true)
        case .utf16BE:
            let stripped = data.starts(with: [0xFE, 0xFF]) ? data.dropFirst(2) : data[...]
            let payload = byteTruncated ? trimUTF16CutSuffix(stripped, littleEndian: false) : stripped
            decoded = try strictUTF16(payload, littleEndian: false)
        case .gb18030, .shiftJIS, .eucKR, .windows1252, .isoLatin1:
            let candidate = byteTruncated ? trimTrailingNonASCIICut(data, maxDrop: encoding == .gb18030 ? 3 : 1) : data
            decoded = String(data: candidate, encoding: encoding.stringEncoding)
                ?? (byteTruncated ? String(data: data, encoding: encoding.stringEncoding) : nil)
        }
        guard let source = decoded else { return nil }
        for (index, unit) in source.utf16.enumerated() {
            if index % 4_096 == 0 { try Task.checkCancellation() }
            if unit == 0 || (unit < 32 && unit != 9 && unit != 10 && unit != 13 && unit != 12) {
                return nil
            }
        }
        let full = try buildLayout(source, lineLimit: maximumLines, lineLengthLimit: maximumLineLength)
        let text: String
        let layout: FileContentLayout
        let lineTruncated: Bool
        if let full {
            text = source
            layout = full
            lineTruncated = false
        } else {
            let capped = try truncateWithLayout(source, lineLimit: prefixPreviewLines, lineLengthLimit: prefixPreviewLineLength)
            text = capped.text
            layout = capped.layout
            lineTruncated = true
        }
        let truncated = byteTruncated || lineTruncated
        let shownBytes = Int64(data.count)
        return FallbackTextResult(
            metadata: metadata,
            text: text,
            plain: truncated || data.count > automaticLimit,
            layout: layout,
            shownBytes: shownBytes,
            truncated: truncated
        )
    }

    static func readPrefixPreview(_ url: URL) throws -> FallbackTextResult {
        let (metadata, data, byteTruncated) = try readPrefixBytes(url, maxBytes: prefixPreviewBytes)
        guard metadata.isRegularFile else {
            throw posixError(EINVAL)
        }
        let decoded: String
        if data.starts(with: [0xFF, 0xFE]) {
            let stripped = data.dropFirst(2)
            let payload = byteTruncated ? trimUTF16CutSuffix(stripped, littleEndian: true) : stripped
            decoded = (try strictUTF16(payload, littleEndian: true)) ?? String(decoding: data, as: UTF8.self)
        } else if data.starts(with: [0xFE, 0xFF]) {
            let stripped = data.dropFirst(2)
            let payload = byteTruncated ? trimUTF16CutSuffix(stripped, littleEndian: false) : stripped
            decoded = (try strictUTF16(payload, littleEndian: false)) ?? String(decoding: data, as: UTF8.self)
        } else {
            let stripped = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
            let trimmed = byteTruncated ? trimIncompleteUTF8Suffix(stripped) : stripped
            decoded = String(data: trimmed, encoding: .utf8) ?? String(decoding: trimmed, as: UTF8.self)
        }
        let sanitized = try sanitizeControlCharacters(decoded)
        let capped = try truncateWithLayout(sanitized, lineLimit: prefixPreviewLines, lineLengthLimit: prefixPreviewLineLength)
        return FallbackTextResult(
            metadata: metadata,
            text: capped.text,
            plain: true,
            layout: capped.layout,
            shownBytes: Int64(data.count),
            truncated: byteTruncated || capped.truncated
        )
    }

    static func readForcedText(_ url: URL) throws -> FallbackTextResult {
        let (metadata, data, byteTruncated) = try readPrefixBytes(url, maxBytes: prefixPreviewBytes)
        guard metadata.isRegularFile else {
            throw posixError(EINVAL)
        }
        let trimmed = byteTruncated ? trimIncompleteUTF8Suffix(data) : data
        let lossy = String(decoding: trimmed, as: UTF8.self)
        let sanitized = try sanitizeControlCharacters(lossy)
        let capped = try truncateWithLayout(sanitized, lineLimit: prefixPreviewLines, lineLengthLimit: prefixPreviewLineLength)
        return FallbackTextResult(
            metadata: metadata,
            text: capped.text,
            plain: true,
            layout: capped.layout,
            shownBytes: Int64(data.count),
            truncated: byteTruncated || capped.truncated
        )
    }

    static func historicalDocument(in directory: URL, revision: GitBlameRevision) async throws -> FileContentDocument {
        guard let data = try await GitFileContent.read(at: directory, path: revision.path,
                                                       version: .revision(revision.hash), maximumBytes: maximumBytes),
              case let .text(source, plain, layout) = try decode(data, plain: data.count > automaticLimit) else {
            throw GitExecutionError(description: String(localized: "Cannot Preview File"))
        }
        return FileContentDocument(text: source, plain: plain, layout: layout)
    }

    static func decode(_ data: Data, plain: Bool) throws -> FileContentSnapshot.Content {
        let source: String?
        if data.starts(with: [0xFF, 0xFE]) {
            source = try strictUTF16(data.dropFirst(2), littleEndian: true)
        } else if data.starts(with: [0xFE, 0xFF]) {
            source = try strictUTF16(data.dropFirst(2), littleEndian: false)
        } else {
            let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
            for (index, byte) in bytes.enumerated() {
                if index % 8_192 == 0 { try Task.checkCancellation() }
                if byte == 0 || (byte < 32 && byte != 9 && byte != 10 && byte != 13 && byte != 12) {
                    return .unavailable(.binary)
                }
            }
            source = String(data: bytes, encoding: .utf8)
        }
        guard let source else { return .unavailable(.encoding) }
        var lines = 1
        var length = 0
        var previousWasCR = false
        var columns = 0
        var maximumColumns = 0
        var lineStarts = [0]
        for (index, unit) in source.utf16.enumerated() {
            if index % 4_096 == 0 { try Task.checkCancellation() }
            if unit == 0 || (unit < 32 && unit != 9 && unit != 10 && unit != 13 && unit != 12) {
                return .unavailable(.binary)
            }
            if unit == 10 || unit == 13 || unit == 0x2028 || unit == 0x2029 {
                maximumColumns = max(maximumColumns, columns)
                columns = 0
                if unit != 10 || !previousWasCR {
                    lines += 1
                    lineStarts.append(index + 1)
                } else {
                    lineStarts[lineStarts.count - 1] = index + 1
                }
                length = 0
                if lines > maximumLines { return .unavailable(.tooManyLines) }
            } else {
                length += 1
                columns = unit == 9 ? (columns / 4 + 1) * 4 : columns + (unit >= 0x2E80 ? 2 : 1)
                if length > maximumLineLength { return .unavailable(.lineTooLong) }
            }
            previousWasCR = unit == 13
        }
        return .text(source, plain: plain, layout: FileContentLayout(
            lineCount: lines, maximumColumns: max(maximumColumns, columns), lineStarts: lineStarts))
    }

    private static func readPrefixBytes(_ url: URL, maxBytes: Int) throws -> (FileContentMetadata, Data, Bool) {
        try Task.checkCancellation()
        let descriptor = url.withUnsafeFileSystemRepresentation {
            Darwin.open($0!, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw posixError() }
        let metadata = FileContentMetadata(info)
        guard metadata.isRegularFile else {
            return (metadata, Data(), false)
        }
        var data = Data()
        while data.count < maxBytes {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: min(64 * 1_024, maxBytes - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        let truncated = metadata.size > Int64(data.count)
        return (metadata, data, truncated)
    }

    private static func sniffSample(_ data: Data, isCut: Bool) throws -> FileContentRestriction? {
        guard !data.isEmpty else { return nil }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let littleEndian = data.starts(with: [0xFF, 0xFE])
            let stripped = data.dropFirst(2)
            let payload = isCut ? trimUTF16CutSuffix(stripped, littleEndian: littleEndian) : stripped
            guard let source = try strictUTF16(payload, littleEndian: littleEndian) else {
                return .encoding
            }
            for unit in source.utf16 {
                if unit == 0 || (unit < 32 && unit != 9 && unit != 10 && unit != 13 && unit != 12) {
                    return .binary
                }
            }
            return nil
        }
        let stripped = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        for byte in stripped {
            if byte == 0 || (byte < 32 && byte != 9 && byte != 10 && byte != 13 && byte != 12) {
                return .binary
            }
        }
        let trimmed = isCut ? trimIncompleteUTF8Suffix(stripped) : stripped
        return String(data: trimmed, encoding: .utf8) == nil ? .encoding : nil
    }

    private static func trimIncompleteUTF8Suffix(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let bytes = Array(data)
        var index = bytes.count - 1
        var continuations = 0
        while index >= 0 && continuations < 3 && (bytes[index] & 0xC0) == 0x80 {
            continuations += 1
            index -= 1
        }
        guard index >= 0 else { return data }
        let lead = bytes[index]
        let expectedLength: Int
        if lead < 0x80 {
            expectedLength = 1
        } else if (lead & 0xE0) == 0xC0 {
            expectedLength = 2
        } else if (lead & 0xF0) == 0xE0 {
            expectedLength = 3
        } else if (lead & 0xF8) == 0xF0 {
            expectedLength = 4
        } else {
            return data
        }
        let available = bytes.count - index
        if available < expectedLength {
            return Data(bytes.prefix(index))
        }
        return data
    }

    private static func trimUTF16CutSuffix(_ data: Data.SubSequence, littleEndian: Bool) -> Data.SubSequence {
        var end = data.endIndex
        let count = end - data.startIndex
        if count % 2 == 1 {
            end -= 1
        }
        if end - data.startIndex >= 2 {
            let first = UInt16(data[end - 2])
            let second = UInt16(data[end - 1])
            let unit = littleEndian ? first | second << 8 : first << 8 | second
            if (0xD800...0xDBFF).contains(unit) {
                end -= 2
            }
        }
        return data[data.startIndex..<end]
    }

    private static func trimTrailingNonASCIICut(_ data: Data, maxDrop: Int) -> Data {
        guard !data.isEmpty else { return data }
        var end = data.count
        var dropped = 0
        while end > 0 && dropped < maxDrop && data[end - 1] >= 0x80 {
            end -= 1
            dropped += 1
        }
        return end < data.count ? data.prefix(end) : data
    }

    private static func sanitizeControlCharacters(_ source: String) throws -> String {
        var needsSanitize = false
        for (index, scalar) in source.unicodeScalars.enumerated() {
            if index % 8_192 == 0 { try Task.checkCancellation() }
            let value = scalar.value
            if value == 0 || (value < 32 && value != 9 && value != 10 && value != 13) || value == 0x7F {
                needsSanitize = true
                break
            }
        }
        guard needsSanitize else { return source }
        var output = String.UnicodeScalarView()
        output.reserveCapacity(source.unicodeScalars.count)
        let replacement = Unicode.Scalar(0xFFFD)!
        for (index, scalar) in source.unicodeScalars.enumerated() {
            if index % 8_192 == 0 { try Task.checkCancellation() }
            let value = scalar.value
            if value == 0 || (value < 32 && value != 9 && value != 10 && value != 13) || value == 0x7F {
                output.append(replacement)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }

    private static func buildLayout(_ source: String, lineLimit: Int, lineLengthLimit: Int) throws -> FileContentLayout? {
        var lines = 1
        var length = 0
        var previousWasCR = false
        var columns = 0
        var maximumColumns = 0
        var lineStarts = [0]
        for (index, unit) in source.utf16.enumerated() {
            if index % 4_096 == 0 { try Task.checkCancellation() }
            if unit == 10 || unit == 13 || unit == 0x2028 || unit == 0x2029 {
                maximumColumns = max(maximumColumns, columns)
                columns = 0
                if unit != 10 || !previousWasCR {
                    lines += 1
                    lineStarts.append(index + 1)
                } else {
                    lineStarts[lineStarts.count - 1] = index + 1
                }
                length = 0
                if lines > lineLimit { return nil }
            } else {
                length += 1
                columns = unit == 9 ? (columns / 4 + 1) * 4 : columns + (unit >= 0x2E80 ? 2 : 1)
                if length > lineLengthLimit { return nil }
            }
            previousWasCR = unit == 13
        }
        return FileContentLayout(lineCount: lines, maximumColumns: max(maximumColumns, columns), lineStarts: lineStarts)
    }

    private static func truncateWithLayout(_ source: String, lineLimit: Int, lineLengthLimit: Int) throws -> (text: String, layout: FileContentLayout, truncated: Bool) {
        var units = [UInt16]()
        var lines = 1
        var length = 0
        var previousWasCR = false
        var columns = 0
        var maximumColumns = 0
        var lineStarts = [0]
        var truncated = false
        let utf16 = Array(source.utf16)
        units.reserveCapacity(utf16.count)
        var i = 0
        while i < utf16.count {
            if i % 4_096 == 0 { try Task.checkCancellation() }
            let unit = utf16[i]
            if unit == 10 || unit == 13 || unit == 0x2028 || unit == 0x2029 {
                maximumColumns = max(maximumColumns, columns)
                columns = 0
                if unit != 10 || !previousWasCR {
                    if lines >= lineLimit {
                        truncated = true
                        break
                    }
                    units.append(unit)
                    lines += 1
                    lineStarts.append(units.count)
                } else {
                    units.append(unit)
                    lineStarts[lineStarts.count - 1] = units.count
                }
                length = 0
                previousWasCR = unit == 13
                i += 1
            } else {
                if length >= lineLengthLimit {
                    truncated = true
                    break
                }
                // Keep surrogate pairs intact when stopping at the line-length limit.
                if (0xD800...0xDBFF).contains(unit) && i + 1 < utf16.count && (0xDC00...0xDFFF).contains(utf16[i + 1]) {
                    if length + 2 > lineLengthLimit {
                        truncated = true
                        break
                    }
                    units.append(unit)
                    units.append(utf16[i + 1])
                    length += 2
                    columns += 2
                    i += 2
                } else {
                    units.append(unit)
                    length += 1
                    columns = unit == 9 ? (columns / 4 + 1) * 4 : columns + (unit >= 0x2E80 ? 2 : 1)
                    i += 1
                }
                previousWasCR = false
            }
        }
        let resultText = truncated ? String(decoding: units, as: UTF16.self) : source
        return (
            resultText,
            FileContentLayout(lineCount: lines, maximumColumns: max(maximumColumns, columns), lineStarts: lineStarts),
            truncated
        )
    }

    private static func strictUTF16(_ data: Data.SubSequence, littleEndian: Bool) throws -> String? {
        guard data.count.isMultiple(of: 2) else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(data.count / 2)
        var highSurrogate = false
        var offset = data.startIndex
        while offset < data.endIndex {
            if (offset - data.startIndex) % 8_192 == 0 { try Task.checkCancellation() }
            let first = UInt16(data[offset])
            let second = UInt16(data[offset + 1])
            let unit = littleEndian ? first | second << 8 : first << 8 | second
            if highSurrogate {
                guard (0xDC00...0xDFFF).contains(unit) else { return nil }
                highSurrogate = false
            } else if (0xD800...0xDBFF).contains(unit) {
                highSurrogate = true
            } else if (0xDC00...0xDFFF).contains(unit) {
                return nil
            }
            units.append(unit)
            offset += 2
        }
        guard !highSurrogate else { return nil }
        return String(decoding: units, as: UTF16.self)
    }

    private static func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}
