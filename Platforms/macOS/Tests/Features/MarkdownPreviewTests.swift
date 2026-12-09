import AppKit
import FoldGitTestSupport
import SwiftUI
import XCTest
@testable import FoldGit

@MainActor
final class MarkdownPreviewTests: XCTestCase {
    func testRepositoryReferencesStayWithinRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("outside"), withDestinationURL: root.deletingLastPathComponent())
        try Data().write(to: root.appendingPathComponent("README EN.md"))
        let location = MarkdownLocation(directory: root, path: "docs/guide.md")
        XCTAssertEqual(location.relativePath("../README%20EN.md#intro"), "README EN.md")
        for target in ["../../secret.md", "../outside/secret.md", "file:///etc/hosts", "https://example.org/x.png", "//example.org/x.png"] {
            XCTAssertNil(location.relativePath(target))
        }
    }

    func testRevisionPreviewReadsCommittedContentAfterWorkingTreeDeletion() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }
        try repository.write("docs/guide.md", "# Committed guide")
        try await repository.commit("Add guide")
        try FileManager.default.removeItem(at: repository.url.appendingPathComponent("docs/guide.md"))
        let view = RevisionDocumentView(directory: repository.url, version: .revision("HEAD"), path: "docs/guide.md")
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        for _ in 0..<100 {
            if reader(in: host)?.string.contains("Committed guide") == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Historical preview did not display the committed Markdown file")
    }

    func testMermaidStandaloneAndInvalidDiagram() async throws {
        let parts = try await MarkdownDocument.parse("flowchart LR\n A --> B", kind: .mermaid)
        guard case let .code(source, language, _) = parts.first else { return XCTFail("Missing diagram") }
        XCTAssertEqual(language, "mermaid")
        let (_, pdf) = try await MermaidPreview.shared.render(source: source, width: 90, dark: true)
        XCTAssertNotNil(NSImage(data: pdf))
        do {
            _ = try await MermaidPreview.shared.render(source: "invalid diagram", width: 600, dark: false)
            XCTFail("Invalid Mermaid should use the source fallback")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
    }

    func testHTMLPicturesAndMixedInlineMarkup() async throws {
        let source = """
        <p align="center"><a href="guide.md"><picture>
          <source media="(prefers-color-scheme: dark)" srcset="dark.png">
          <source media="(prefers-color-scheme: light)" srcset="light.png">
          <img alt="A &amp; B" src="fallback.png" width="64">
        </picture></a><br>Caption</p>

        <h1 align="center">Title</h1>

        Before <a href="guide.md">**read** `code`</a> after.

        <section>Readable<script>neverDisplay()</script><style>.hidden {}</style></section>

        `<img src="literal.png">`

        ```html
        <br>
        ```
        """
        let parts = try await MarkdownDocument.parse(source, kind: .markdown)
        let images = parts.compactMap { part -> (MarkdownImage, MarkdownStyle)? in
            if case let .image(image, style) = part { return (image, style) }
            return nil
        }
        XCTAssertEqual(images.count, 1)
        let (image, style) = try XCTUnwrap(images.first)
        XCTAssertEqual(image.targets(dark: true), ["dark.png", "fallback.png"])
        XCTAssertEqual(image.targets(dark: false), ["light.png", "fallback.png"])
        XCTAssertEqual(image.alt, "A & B")
        XCTAssertEqual(image.width, "64")
        XCTAssertEqual(style.link, "guide.md")
        XCTAssertTrue(style.centered)
        let runs = parts.compactMap { part -> (String, MarkdownStyle)? in
            if case let .text(value, style) = part { return (value, style) }
            return nil
        }
        XCTAssertTrue(runs.contains { $0.0 == "read" && $0.1.bold && $0.1.link == "guide.md" })
        XCTAssertTrue(runs.contains { $0.0 == "<img src=\"literal.png\">" && $0.1.code })
        let text = runs.map(\.0).joined()
        XCTAssertTrue(runs.contains { $0.0 == "Title" && $0.1.heading == 1 && $0.1.centered })
        XCTAssertTrue(text.contains("\nCaption"))
        XCTAssertTrue(text.contains("Readable"))
        XCTAssertFalse(text.contains("neverDisplay"))
        XCTAssertFalse(text.contains(".hidden"))
        XCTAssertTrue(parts.contains { if case let .code(value, _, _) = $0 { return value == "<br>\n" }; return false })
    }

    func testHistoricalHTMLPictureRendersThemedAttachmentsAndFallback() async throws {
        let repo = try await TestRepository.create()
        defer { repo.remove() }
        let source = """
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="dark.png">
          <source media="(prefers-color-scheme: light)" srcset="missing.png">
          <img src="fallback.png" alt="Example">
        </picture>
        """
        try repo.write("docs/guide.md", source)
        for (name, width) in [("dark.png", 12), ("fallback.png", 8)] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 4,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: repo.url.appendingPathComponent("docs/" + name))
        }
        try await repo.commit("Add themed pictures")
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("docs"))
        for dark in [false, true] {
            let view = RevisionDocumentView(directory: repo.url, version: .revision("HEAD"), path: "docs/guide.md")
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            var image: NSImage?
            for _ in 0..<100 {
                if let storage = reader(in: host)?.textStorage {
                    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                        image = image ?? ((value as? NSTextAttachment)?.attachmentCell as? NSTextAttachmentCell)?.image
                    }
                }
                if image != nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(image?.size.width, dark ? 12 : 8)
        }
    }

    func testFormattedDocumentInFileViewer() async throws {
        for language in ["en", "zh"] {
            for dark in [false, true] {
                try await verifyFilePreview(language: language, dark: dark)
            }
        }
    }

    private func verifyFilePreview(language: String, dark: Bool) async throws {
        let chinese = language == "zh"
        let heading = chinese ? "发布流程" : "Release workflow"
        let source = """
        # \(heading)

        \(chinese ? "从代码审查到发布，每次合并都经过相同的检查。" : "Every change follows the same path from code review to release.")

        ```mermaid
        flowchart LR
          A[\(chinese ? "提交" : "Commit")] --> B[\(chinese ? "审查" : "Review")]
          B --> C[\(chinese ? "测试" : "Test")]
          C --> D[\(chinese ? "发布" : "Release")]
        ```

        ## \(chinese ? "合并前检查" : "Before merging")

        - [x] \(chinese ? "阅读完整文件并审查差异" : "Read the complete file and review the diff")
        - [ ] \(chinese ? "核对示例与文档" : "Check examples against the documentation")

        | \(chinese ? "命令" : "Command") | \(chinese ? "用途" : "Purpose") |
        | --- | --- |
        | `swift test` | \(chinese ? "运行测试" : "Run the test suite") |
        """
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try source.write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let store = FileContentStore()
        store.show(directory: root, path: "README.md")
        await store.readTask?.value
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let view = FileContentView(store: store, path: "README.md", findRequest: nil)
            .environment(\.folder, root)
            .defaultAppStorage(defaults)
            .environment(\.locale, Locale(identifier: chinese ? "zh-Hans" : "en"))
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFront(nil)
        for _ in 0..<100 {
            if reader(in: host)?.string.contains("swift test") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try XCTUnwrap(reader(in: host))
        XCTAssertTrue(text.string.contains(heading))
        XCTAssertTrue(text.string.contains("☑"))
        let storage = try XCTUnwrap(text.textStorage)
        var diagram: DiagramAttachment?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let attachment = value as? DiagramAttachment { diagram = attachment }
        }
        for _ in 0..<100 {
            text.display()
            if diagram?.diagram != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNotNil(diagram?.diagram)
        XCTAssertGreaterThan(text.bounds.width, 300)
    }

    func testHTMLFragmentEdgeCasesWithoutSwiftSoup() async throws {
        let source = """
        <!-- hidden comment with <img src="ignored.png"> -->
        <p align=center>First&nbsp;line<br/>Second&#x20;line&#39;s &amp; &#128640;</p>
        <DIV><B>Bold</B> <I>Italic</I> <A HREF='docs/a.md'>Link</A></DIV>
        <script>const x = "<img src='bad.png'>"; if (a < b) {}</script>
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="dark@2x.png 2x, dark.png 1x">
          <img src="fallback.png" alt="Logo &quot;X&quot;" width=50%>
        </picture>
        """
        let parts = try await MarkdownDocument.parse(source, kind: .markdown)
        let texts = parts.compactMap { part -> (String, MarkdownStyle)? in
            if case let .text(value, style) = part { return (value, style) }
            return nil
        }
        let joined = texts.map(\.0).joined()
        XCTAssertFalse(joined.contains("ignored.png"))
        XCTAssertFalse(joined.contains("bad.png"))
        XCTAssertTrue(joined.contains("First\u{00A0}line\nSecond line's & 🚀"))
        XCTAssertTrue(texts.contains { $0.0 == "Bold" && $0.1.bold })
        XCTAssertTrue(texts.contains { $0.0 == "Italic" && $0.1.italic })
        XCTAssertTrue(texts.contains { $0.0 == "Link" && $0.1.link == "docs/a.md" })
        let images = parts.compactMap { part -> MarkdownImage? in
            if case let .image(image, _) = part { return image }
            return nil
        }
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images[0].alt, "Logo \"X\"")
        XCTAssertEqual(images[0].width, "50%")
        XCTAssertEqual(images[0].darkSource, "dark@2x.png")
    }

    func testHeadingsAndRelativeSourceLinksWithLineNumbers() async throws {
        var seen: [String: Int] = [:]
        XCTAssertEqual(MarkdownDocument.slug(for: "Getting Started!", seen: &seen), "getting-started")
        XCTAssertEqual(MarkdownDocument.slug(for: "Getting Started!", seen: &seen), "getting-started-1")

        let source = """
        # Intro

        <h2>Intro</h2>
        """
        let parts = try await MarkdownDocument.parse(source, kind: .markdown)
        let headings = parts.compactMap { part -> (Int, String)? in
            if case let .heading(level, title) = part { return (level, title) }
            return nil
        }
        XCTAssertEqual(headings.count, 2)
        XCTAssertEqual(headings[0].0, 1)
        XCTAssertEqual(headings[0].1, "Intro")
        XCTAssertEqual(headings[1].0, 2)
        XCTAssertEqual(headings[1].1, "Intro")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("line 1\n".utf8).write(to: root.appendingPathComponent("Sources/App.swift"))

        let location = MarkdownLocation(directory: root, path: "docs/README.md")
        XCTAssertEqual(location.resolveLink("#getting-started"), .anchor("getting-started"))
        XCTAssertEqual(location.resolveLink("../Sources/App.swift#L42"), .file(path: "Sources/App.swift", line: 42))
        XCTAssertEqual(location.resolveLink("../Sources/App.swift#L10-L25"), .file(path: "Sources/App.swift", line: 10))
        XCTAssertEqual(location.resolveLink("../Sources/App.swift"), .file(path: "Sources/App.swift", line: nil))
        XCTAssertNil(location.resolveLink("../../outside.swift#L1"))
        XCTAssertNil(location.resolveLink("https://example.com/path#L1"))
    }

    func testMarkdownEmbeddedSVGLoadsInWorkingTreeAndCommittedHistory() async throws {
        let repo = try await TestRepository.create()
        defer { repo.remove() }
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><rect width="32" height="32" fill="green"/></svg>"#
        try repo.write("docs/diagram.svg", svg)
        try repo.write("docs/guide.md", "![Diagram](diagram.svg)\n")
        try await repo.commit("Add embedded SVG")

        let workingLocation = MarkdownLocation(directory: repo.url, path: "docs/guide.md", version: .workingTree)
        let workingImage = await workingLocation.image("diagram.svg")
        XCTAssertEqual(workingImage?.pixelWidth, 32)
        XCTAssertEqual(workingImage?.format, "SVG")

        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("docs"))
        let committedLocation = MarkdownLocation(directory: repo.url, path: "docs/guide.md", version: .revision("HEAD"))
        let committedImage = await committedLocation.image("diagram.svg")
        XCTAssertEqual(committedImage?.pixelWidth, 32)
        XCTAssertEqual(committedImage?.format, "SVG")
    }

    private func reader(in view: NSView) -> MarkdownTextView? {
        if let text = view as? MarkdownTextView { return text }
        for child in view.subviews {
            if let text = reader(in: child) { return text }
        }
        return nil
    }
}
