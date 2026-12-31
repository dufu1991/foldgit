import Darwin
import Foundation
import Testing
@testable import FoldGit

struct FileContentReaderTests {
    @Test func strictEncodingsPreserveUnicodeAndLineEndings() throws {
        let source = "let greeting = \"中文 😀\"\r\n\t// 完整内容\n"
        for data in [Data(source.utf8), Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8),
                     Data([0xFF, 0xFE]) + source.data(using: .utf16LittleEndian)!,
                     Data([0xFE, 0xFF]) + source.data(using: .utf16BigEndian)!] {
            guard case .text(let text, let plain, _) = try FileContentReader.decode(data, plain: false) else {
                Issue.record("Valid text was rejected")
                return
            }
            #expect(text == source)
            #expect(!plain)
            #expect(!text.contains("\u{FFFD}"))
        }
        guard case .text(let text, _, _) = try FileContentReader.decode(Data(), plain: false) else {
            Issue.record("Empty text was rejected")
            return
        }
        #expect(text.isEmpty)
    }

    @Test func invalidEncodingAndBinaryContentAreNeverRepaired() throws {
        for bytes: [UInt8] in [[0xC0, 0xAF], [0xE4, 0xB8], [0xFF, 0xFE, 0x00], [0xFF, 0xFE, 0x00, 0xD8]] {
            guard case .unavailable(.encoding) = try FileContentReader.decode(Data(bytes), plain: false) else {
                Issue.record("Invalid encoding was accepted")
                return
            }
        }
        for bytes: [UInt8] in [[65, 0, 66], [0x89, 0x50, 0x4E, 0x47], [1, 2, 3]] {
            guard case .unavailable = try FileContentReader.decode(Data(bytes), plain: false) else {
                Issue.record("Binary data was accepted")
                return
            }
        }
    }

    @Test func lineLimitsCountCRLFOnceAndMeasureUTF16Units() throws {
        let maximum = FileContentReader.maximumLineLength
        guard case .text = try FileContentReader.decode(Data(String(repeating: "😀", count: maximum / 2).utf8), plain: false) else {
            Issue.record("Line at the limit was rejected")
            return
        }
        guard case .unavailable(.lineTooLong) = try FileContentReader.decode(
            Data(String(repeating: "😀", count: maximum / 2 + 1).utf8), plain: false) else {
            Issue.record("Long UTF-16 line was accepted")
            return
        }
        for newline in ["\r\n", "\n", "\r", "\u{2028}", "\u{2029}"] {
            let source = String(repeating: newline, count: FileContentReader.maximumLines - 1)
            guard case .text = try FileContentReader.decode(Data(source.utf8), plain: false) else {
                Issue.record("Line count at the limit was rejected")
                return
            }
            guard case .unavailable(.tooManyLines) = try FileContentReader.decode(Data((source + newline).utf8), plain: false) else {
                Issue.record("Too many lines were accepted")
                return
            }
        }
    }

    @Test func byteLimitsRequireExplicitLoadingAndNeverTruncate() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        for size in [FileContentReader.automaticLimit - 1, FileContentReader.automaticLimit,
                     FileContentReader.automaticLimit + 1, FileContentReader.maximumBytes,
                     FileContentReader.maximumBytes + 1] {
            // Short lines keep this fixture within the independent line limits, including at 10 MiB.
            var data = Data(repeating: 65, count: size)
            for offset in stride(from: 127, to: size, by: 128) { data[offset] = 10 }
            try data.write(to: url)
            let automatic = try FileContentReader.read(url, allowLarge: false)
            #expect(automatic.metadata.size == size)
            if size <= FileContentReader.automaticLimit {
                guard case .text(let text, let plain, _) = automatic.content else {
                    Issue.record("Small file was not automatically loaded")
                    return
                }
                #expect(Data(text.utf8) == data)
                #expect(!plain)
            } else if size <= FileContentReader.maximumBytes {
                guard case .requiresLoad = automatic.content else {
                    Issue.record("Large file was automatically loaded")
                    return
                }
                let manual = try FileContentReader.read(url, allowLarge: true)
                guard case .text(let text, let plain, _) = manual.content else {
                    Issue.record("Explicit loading failed")
                    return
                }
                #expect(plain)
                #expect(Data(text.utf8) == data)
            } else {
                guard case .unavailable(.tooLarge) = automatic.content else {
                    Issue.record("Oversized file was not rejected")
                    return
                }
            }
        }
    }

    @Test func specialFilesAndSymbolicLinksAreNotRead() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: URL(fileURLWithPath: "/dev/zero"))
        guard case .unavailable(.notRegular) = try FileContentReader.read(url, allowLarge: true).content else {
            Issue.record("Symbolic link was followed")
            return
        }
        try FileManager.default.removeItem(at: url)
        #expect(mkfifo(url.path, 0o600) == 0)
        guard case .unavailable(.notRegular) = try FileContentReader.read(url, allowLarge: true).content else {
            Issue.record("FIFO was opened")
            return
        }
    }

    @Test func cancelledReadsAndTokenizationStop() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try FileContentReader.read(temporaryURL(), allowLarge: true)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let highlighting = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FileSyntaxHighlighter.shared.spans(in: "let value = 1", path: "test.swift")
        }
        await #expect(throws: CancellationError.self) { try await highlighting.value }
    }

    @Test func largeBinaryFilesAreIdentifiedBeforeSizeGate() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        var twoMiBBinary = Data(repeating: 0x41, count: 2 * 1_024 * 1_024)
        twoMiBBinary[100] = 0
        try twoMiBBinary.write(to: url)
        guard case .unavailable(.binary) = try FileContentReader.read(url, allowLarge: false).content else {
            Issue.record("2 MiB binary file should be detected as binary before requiresLoad")
            return
        }

        var oversizedBinary = Data(repeating: 0x41, count: FileContentReader.maximumBytes + 1_024)
        oversizedBinary[0] = 0x89
        oversizedBinary[1] = 0x00
        try oversizedBinary.write(to: url)
        guard case .unavailable(.binary) = try FileContentReader.read(url, allowLarge: false).content else {
            Issue.record("Oversized binary file should be detected as binary before tooLarge")
            return
        }
    }

    @Test func alternateEncodingsDecodeValidTextAndRejectIncompatibleData() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let chinese = "中文编码测试\nhello world\n"
        let gbData = try #require(chinese.data(using: FileTextEncoding.gb18030.stringEncoding))
        try gbData.write(to: url)
        let gbResult = try #require(try FileContentReader.readWithEncoding(url, encoding: .gb18030))
        #expect(gbResult.text == chinese)
        #expect(!gbResult.truncated)
        #expect(!gbResult.plain)

        let japanese = "日本語テスト\n"
        let sjisData = try #require(japanese.data(using: FileTextEncoding.shiftJIS.stringEncoding))
        try sjisData.write(to: url)
        let sjisResult = try #require(try FileContentReader.readWithEncoding(url, encoding: .shiftJIS))
        #expect(sjisResult.text == japanese)

        let utf16 = "UTF-16 without BOM 中文\n"
        try Data(utf16.data(using: .utf16LittleEndian)!).write(to: url)
        let leResult = try #require(try FileContentReader.readWithEncoding(url, encoding: .utf16LE))
        #expect(leResult.text == utf16)

        try Data(utf16.data(using: .utf16BigEndian)!).write(to: url)
        let beResult = try #require(try FileContentReader.readWithEncoding(url, encoding: .utf16BE))
        #expect(beResult.text == utf16)

        try Data("café\n".data(using: .windowsCP1252)!).write(to: url)
        let cp1252Result = try #require(try FileContentReader.readWithEncoding(url, encoding: .windows1252))
        #expect(cp1252Result.text == "café\n")

        // Reject invalid UTF-8 and binary NUL bytes
        try Data([0xC0, 0xAF, 0xFF]).write(to: url)
        #expect(try FileContentReader.readWithEncoding(url, encoding: .utf8) == nil)
        try Data([0x41, 0x00, 0x42]).write(to: url)
        #expect(try FileContentReader.readWithEncoding(url, encoding: .windows1252) == nil)
    }

    @Test func prefixPreviewCapsOversizedManyLinesAndLongLinesSafely() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let largeText = String(repeating: "0123456789abcdef\n", count: 30_000)
        try Data(largeText.utf8).write(to: url)
        let cappedBytes = try FileContentReader.readPrefixPreview(url)
        #expect(cappedBytes.truncated)
        #expect(cappedBytes.plain)
        #expect(cappedBytes.shownBytes == Int64(FileContentReader.prefixPreviewBytes))
        #expect(cappedBytes.layout.lineCount <= FileContentReader.prefixPreviewLines)

        let manyLines = String(repeating: "x\n", count: FileContentReader.maximumLines + 10)
        try Data(manyLines.utf8).write(to: url)
        let cappedLines = try FileContentReader.readPrefixPreview(url)
        #expect(cappedLines.truncated)
        #expect(cappedLines.plain)
        #expect(cappedLines.layout.lineCount == FileContentReader.prefixPreviewLines)

        let longLine = String(repeating: "z", count: FileContentReader.maximumLineLength + 500)
        try Data(longLine.utf8).write(to: url)
        let cappedLine = try FileContentReader.readPrefixPreview(url)
        #expect(cappedLine.truncated)
        #expect(cappedLine.plain)
        #expect(cappedLine.text.utf16.count == FileContentReader.prefixPreviewLineLength)
    }

    @Test func forcedTextSanitizesBinaryBytesAndCapsSize() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var data = Data([0x41, 0x00, 0x07, 0x1B, 0x7F, 0xFF, 0x42, 0x0A])
        data.append(Data(repeating: 0x43, count: FileContentReader.prefixPreviewBytes + 128))
        try data.write(to: url)
        let result = try FileContentReader.readForcedText(url)
        #expect(result.plain)
        #expect(result.truncated)
        #expect(result.text.contains("\u{FFFD}"))
        #expect(!result.text.contains("\0"))
        #expect(!result.text.contains("\u{001B}"))
        #expect(result.text.hasPrefix("A\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}B\n"))
    }

    @Test func hexReaderPaginatesAndFormatsRowsCleanly() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let empty = url.appendingPathExtension("empty")
        defer { try? FileManager.default.removeItem(at: empty) }
        try Data().write(to: empty)
        let (_, emptyDoc) = try FileHexReader.readPage(url: empty, offset: 0)
        #expect(emptyDoc.totalBytes == 0)
        #expect(emptyDoc.bytes.isEmpty)
        #expect(emptyDoc.pageCount == 1)
        #expect(FileHexFormatter.plainText(bytes: Data(), baseOffset: 0).isEmpty)

        let sample = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x41, 0x00, 0x42])
        let lines = FileHexFormatter.plainText(bytes: sample, baseOffset: 0).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0] == "00000000  89 50 4E 47 0D 0A 1A 0A  00 00 00 0D 49 48 44 52  |.PNG........IHDR|")
        #expect(lines[1] == "00000010  41 00 42                                          |A.B|")

        let pageSize = FileHexReader.defaultPageSize
        let payload = Data((0..<(pageSize * 2 + 128)).map { UInt8($0 % 256) })
        try payload.write(to: url)
        let (_, firstPage) = try FileHexReader.readPage(url: url, offset: 0)
        #expect(firstPage.pageCount == 3)
        #expect(firstPage.currentPageIndex == 0)
        #expect(!firstPage.canGoPrevious)
        #expect(firstPage.canGoNext)
        #expect(firstPage.bytes.count == pageSize)

        let (_, middlePage) = try FileHexReader.readPage(url: url, offset: Int64(pageSize + 17))
        #expect(middlePage.pageOffset == Int64(pageSize))
        #expect(middlePage.currentPageIndex == 1)
        #expect(middlePage.canGoPrevious)
        #expect(middlePage.canGoNext)

        let (_, lastPage) = try FileHexReader.readPage(url: url, offset: Int64(pageSize * 2))
        #expect(lastPage.currentPageIndex == 2)
        #expect(lastPage.canGoPrevious)
        #expect(!lastPage.canGoNext)
        #expect(lastPage.bytes.count == 128)

        let link = url.appendingPathExtension("link")
        defer { try? FileManager.default.removeItem(at: link) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: NSError.self) {
            _ = try FileHexReader.readPage(url: link, offset: 0)
        }
    }

    @Test func unavailableDetailsInspectRegularFilesAndSymlinksWithoutOpeningTargets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("foldgit-details-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("target.txt")
        try Data("hello".utf8).write(to: target)
        let regularDetails = FileContentReader.inspectUnavailableDetails(
            url: target, directory: root, metadata: try FileContentReader.inspect(target)
        )
        #expect(regularDetails.fileSize == 5)
        #expect(regularDetails.supportsQuickLook)
        #expect(regularDetails.symlinkTarget == nil)

        let inRepoLink = root.appendingPathComponent("in-repo.link")
        try FileManager.default.createSymbolicLink(at: inRepoLink, withDestinationURL: target)
        let inRepoDetails = FileContentReader.inspectUnavailableDetails(
            url: inRepoLink, directory: root, metadata: try FileContentReader.inspect(inRepoLink)
        )
        #expect(inRepoDetails.targetExists)
        #expect(inRepoDetails.resolvedInRepoPath == "target.txt")
        #expect(inRepoDetails.supportsQuickLook)

        let externalTarget = FileManager.default.temporaryDirectory.appendingPathComponent("foldgit-ext-\(UUID()).txt")
        try Data("external".utf8).write(to: externalTarget)
        defer { try? FileManager.default.removeItem(at: externalTarget) }
        let outRepoLink = root.appendingPathComponent("out-repo.link")
        try FileManager.default.createSymbolicLink(at: outRepoLink, withDestinationURL: externalTarget)
        let outRepoDetails = FileContentReader.inspectUnavailableDetails(
            url: outRepoLink, directory: root, metadata: try FileContentReader.inspect(outRepoLink)
        )
        #expect(outRepoDetails.targetExists)
        #expect(outRepoDetails.resolvedInRepoPath == nil)
        #expect(outRepoDetails.supportsQuickLook)

        let brokenLink = root.appendingPathComponent("broken.link")
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "missing-target.txt")
        let brokenDetails = FileContentReader.inspectUnavailableDetails(
            url: brokenLink, directory: root, metadata: try FileContentReader.inspect(brokenLink)
        )
        #expect(!brokenDetails.targetExists)
        #expect(brokenDetails.resolvedInRepoPath == nil)
        #expect(!brokenDetails.supportsQuickLook)
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("foldgit-content-\(UUID())")
    }
}
