import AppKit
import FoldGitTestSupport
import SwiftUI
import Synchronization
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
        XCTAssertEqual(location.relativePath("/README%20EN.md"), "README EN.md")
        for target in ["../../secret.md", "/../secret.md", "/outside/secret.md", "file:///etc/hosts",
                       "https://example.org/x.png", "//example.org/x.png"] {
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

    func testMermaidWheelZoomAndNativeMagnification() throws {
        let scroll = MermaidScrollView(image: NSImage(size: NSSize(width: 800, height: 600)))
        scroll.scrollerStyle = .legacy
        scroll.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        scroll.tile()
        let canvas = try XCTUnwrap(scroll.documentView)
        let fittedSize = canvas.frame.size
        var reportedZoom: CGFloat = 1
        scroll.onZoom = { reportedZoom = $0 }
        XCTAssertTrue(scroll.allowsMagnification)
        scroll.magnification = 2
        XCTAssertEqual(reportedZoom, 2, accuracy: 0.001)
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: 1, wheel2: 0, wheel3: 0))
        wheel.location = CGPoint(x: 200, y: 180)
        let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
        let point = scroll.contentView.convert(event.locationInWindow, from: nil)
        scroll.scrollWheel(with: event)
        XCTAssertGreaterThan(reportedZoom, 2)
        XCTAssertEqual(reportedZoom, scroll.magnification, accuracy: 0.001)
        let anchor = scroll.contentView.convert(event.locationInWindow, from: nil)
        XCTAssertEqual(anchor.x, point.x, accuracy: 1)
        XCTAssertEqual(anchor.y, point.y, accuracy: 1)
        XCTAssertEqual(canvas.frame.size, fittedSize)
        for _ in 0..<20 { scroll.scrollWheel(with: event) }
        XCTAssertEqual(reportedZoom, 4, accuracy: 0.001)
        let reverseWheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                 wheel1: -1, wheel2: 0, wheel3: 0))
        let reverse = try XCTUnwrap(NSEvent(cgEvent: reverseWheel))
        for _ in 0..<30 { scroll.scrollWheel(with: reverse) }
        XCTAssertEqual(reportedZoom, 0.5, accuracy: 0.001)
        XCTAssertEqual(scroll.contentView.bounds.midX, canvas.frame.midX, accuracy: 1)
        XCTAssertEqual(scroll.contentView.bounds.midY, canvas.frame.midY, accuracy: 1)
        scroll.magnification = 1
        XCTAssertEqual(reportedZoom, 1, accuracy: 0.001)
    }

    func testMermaidHighResolutionWheelAndTrackpadScrolling() throws {
        let scroll = MermaidScrollView(image: NSImage(size: NSSize(width: 800, height: 600)))
        scroll.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        scroll.tile()
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                          wheel1: 0, wheel2: 0, wheel3: 0))
        wheel.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0.125)
        wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        let tick = try XCTUnwrap(NSEvent(cgEvent: wheel))
        for _ in 0..<8 { scroll.scrollWheel(with: tick) }
        XCTAssertEqual(scroll.zoom, 1.1, accuracy: 0.001)

        let trackpad = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                             wheel1: 10, wheel2: 0, wheel3: 0))
        trackpad.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        trackpad.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: trackpad)))
        XCTAssertEqual(scroll.zoom, 1.1, accuracy: 0.001)

        let smoothWheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                               wheel1: 10, wheel2: 0, wheel3: 0))
        smoothWheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: smoothWheel)))
        XCTAssertEqual(scroll.zoom, 1.21, accuracy: 0.001)
    }

    func testMermaidTaggedWheelZoomStopsBeforeMomentum() throws {
        let scroll = MermaidScrollView(image: NSImage(size: NSSize(width: 800, height: 600)))
        scroll.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        scroll.tile()

        // Pixel deltas from a smoothed wheel burst, followed by its first momentum frame.
        let pixels: [Int32] = [-2, -2, -4, -7, -9, -15, -18, -23, -24, -23, -30, -31, -36, -35, -34, -35, -33, -31]
        for (index, delta) in (pixels + [-15]).enumerated() {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                              wheel1: delta, wheel2: 0, wheel3: 0))
            wheel.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            wheel.setIntegerValueField(.eventSourceUserData, value: 1)
            let momentum = index == pixels.count
            wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: momentum ? 4 : 2)
            wheel.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum ? 1 : 0)
            scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        }
        XCTAssertEqual(scroll.zoom, pow(1.1, -3.92), accuracy: 0.001)
    }

    func testMermaidZoomAccumulatesSubpixelWheelMovement() throws {
        let scroll = MermaidScrollView(image: NSImage(size: NSSize(width: 800, height: 600)))
        scroll.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        scroll.tile()

        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: 0, wheel2: 0, wheel3: 0))
        for direction in [1.0, -1.0] {
            wheel.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: direction / 8)
            let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
            XCTAssertEqual(event.scrollingDeltaY, 0)
            XCTAssertEqual(event.deltaY, direction / 8)
            for _ in 0..<8 { scroll.scrollWheel(with: event) }
            XCTAssertEqual(scroll.zoom, direction > 0 ? 1.1 : 1, accuracy: 0.001)
        }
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
        XCTAssertEqual(image.targets(dark: true, width: 400, scale: 2), ["dark.png", "fallback.png"])
        XCTAssertEqual(image.targets(dark: false, width: 400, scale: 2), ["light.png", "fallback.png"])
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

    func testFilePreviewShowsRemoteHTMLImageAndLinkedSVGBadge() async throws {
        let repo = try await TestRepository.create()
        defer { repo.remove() }
        try repo.write("README.md", """
        <p align="center"><img src="https://markdown-preview.test/logo.png" alt="Application logo" width="80"></p>

        ## Install

        [![Store badge](https://markdown-preview.test/badge/dynamic/json?style=for-the-badge&label=Edge)](https://example.test/store)

        ![Pending image](https://markdown-preview.test/pending.png)
        """)
        let session = imageSession()
        defer { session.invalidateAndCancel() }
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FileContentStore()
        store.show(directory: repo.url, path: "README.md")
        await store.readTask?.value

        let view = FileContentView(store: store, path: "README.md", findRequest: nil)
            .environment(\.folder, repo.url)
            .environment(\.markdownImageSession, session)
            .defaultAppStorage(defaults)
        let host = NSHostingView(rootView: view)
        let window = makeWindow(host)
        defer { window.close() }

        var images: [(image: NSImage, link: String?)] = []
        var placeholders: [MarkdownImagePlaceholderCell] = []
        try await waitForPreview {
            guard let storage = self.reader(in: host)?.textStorage else { return false }
            images.removeAll()
            placeholders.removeAll()
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                let attachmentCell = (value as? NSTextAttachment)?.attachmentCell
                if let placeholder = attachmentCell as? MarkdownImagePlaceholderCell {
                    placeholders.append(placeholder)
                } else if let cell = attachmentCell as? NSTextAttachmentCell, let image = cell.image {
                    images.append((image, storage.attribute(.link, at: range.location, effectiveRange: nil) as? String))
                }
            }
            return images.count == 2 && placeholders.count == 1
        }
        let text = try XCTUnwrap(reader(in: host)?.string)
        XCTAssertTrue(text.contains("Install"))
        XCTAssertFalse(text.contains("Pending image"))
        XCTAssertFalse(text.contains("Application logo"))
        XCTAssertFalse(text.contains("Store badge"))
        XCTAssertEqual(placeholders.map(\.label), ["Pending image"])
        XCTAssertGreaterThan(placeholders[0].cellSize().width, 100)
        XCTAssertGreaterThan(placeholders[0].cellSize().height, 100)
        XCTAssertEqual(images.map { $0.image.size.width }, [80, 56])
        XCTAssertEqual(images.compactMap(\.link), ["https://example.test/store"])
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
        XCTAssertEqual(images[0].targets(dark: true, width: 400, scale: 2).first, "dark@2x.png")
        XCTAssertEqual(images[0].targets(dark: true, width: 400, scale: 1).first, "dark.png")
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
        try repo.write("docs/guide.md", "![Diagram](/docs/diagram.svg)\n")
        try await repo.commit("Add embedded SVG")

        let workingLocation = MarkdownLocation(directory: repo.url, path: "docs/guide.md", version: .workingTree)
        let workingImage = try await workingLocation.image("/docs/diagram.svg").get()
        XCTAssertEqual(workingImage.pixelWidth, 32)
        XCTAssertEqual(workingImage.format, "SVG")

        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("docs"))
        let committedLocation = MarkdownLocation(directory: repo.url, path: "docs/guide.md", version: .revision("HEAD"))
        let committedImage = try await committedLocation.image("/docs/diagram.svg").get()
        XCTAssertEqual(committedImage.pixelWidth, 32)
        XCTAssertEqual(committedImage.format, "SVG")
    }

    func testResponsiveHTMLImageChoosesWidthAndDensityAndFitsExplicitHeight() async throws {
        let parts = try await MarkdownDocument.parse("""
        <img src="fallback.webp" height="90" srcset="small.webp 320w, medium.webp?crop=1,2 640w, large.webp 1280w">

        <img src="standard.webp" width="160" height="40" srcset="retina.webp 2x">

        <img src="standard.webp" srcset="retina.webp 2x">
        """, kind: .markdown)
        let images = parts.compactMap { part -> MarkdownImage? in
            if case let .image(image, _) = part { return image }
            return nil
        }
        XCTAssertEqual(images.count, 3)
        let byWidth = images[0]
        let byScale = images[1]
        let intrinsicByScale = images[2]
        XCTAssertEqual(byWidth.targets(dark: false, width: 280, scale: 2), ["medium.webp?crop=1,2", "fallback.webp"])
        XCTAssertEqual(byWidth.targets(dark: false, width: 180, scale: 1), ["small.webp", "fallback.webp"])
        XCTAssertEqual(byScale.targets(dark: false, width: 500, scale: 1), ["standard.webp"])
        XCTAssertEqual(byScale.targets(dark: false, width: 500, scale: 2), ["retina.webp", "standard.webp"])
        XCTAssertEqual(intrinsicByScale.resolvedTargets(dark: false, width: 500, scale: 2), [
            MarkdownImage.Target(url: "retina.webp", density: 2),
            MarkdownImage.Target(url: "standard.webp", density: 1),
        ])
        let intrinsic = CGSize(width: 100, height: 50)
        XCTAssertEqual(byWidth.displaySize(for: intrinsic, availableWidth: 300), CGSize(width: 180, height: 90))
        XCTAssertEqual(byWidth.displaySize(for: intrinsic, availableWidth: 100), CGSize(width: 100, height: 50))
        XCTAssertEqual(byScale.displaySize(for: intrinsic, availableWidth: 80, density: 2), CGSize(width: 80, height: 20))
        XCTAssertEqual(byScale.displaySize(for: intrinsic, availableWidth: 500, density: 2), CGSize(width: 160, height: 40))
        XCTAssertEqual(intrinsicByScale.displaySize(for: intrinsic, availableWidth: 500, density: 2), CGSize(width: 50, height: 25))
    }

    func testRemoteImageResponseReasonsAndHTTPSRedirect() async throws {
        let session = imageSession()
        defer { session.invalidateAndCancel() }
        let generic = try await MarkdownRemoteImage.load(imageURL("/redirect"), session: session).get()
        XCTAssertEqual(generic.format, "SVG")
        for (path, failure) in [("/webpage", MarkdownImageFailure.webpage), ("/large", .tooLarge),
                                ("/stream-large", .tooLarge), ("/timeout", .timedOut),
                                ("/forbidden", .accessDenied), ("/generic-webpage", .invalidImage)] {
            let response = await MarkdownRemoteImage.load(imageURL(path), session: session)
            guard case let .failure(reason) = response else { return XCTFail("Expected failure for \(path)") }
            XCTAssertEqual(reason, failure)
        }
        let original = imageURL("/redirect")
        let task = session.dataTask(with: original)
        defer { task.cancel() }
        let redirects = MarkdownRemoteImage.Redirects()
        let response = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: 302, httpVersion: nil, headerFields: nil))
        let https = URLRequest(url: imageURL("/generic"))
        let http = URLRequest(url: try XCTUnwrap(URL(string: "http://markdown-preview.test/generic")))
        let allowed = await redirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: https)
        let rejected = await redirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: http)
        XCTAssertEqual(allowed, https)
        XCTAssertNil(rejected)
    }

    func testRemoteImageToggleAndRetryInFilePreview() async throws {
        let repo = try await TestRepository.create()
        defer { repo.remove() }
        let path = "/retry-\(UUID().uuidString)"
        try repo.write("README.md", "![Store badge](\(imageURL(path)))")
        let session = imageSession()
        defer { session.invalidateAndCancel() }
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preference = AppStorage(wrappedValue: PreferenceDefaults.loadRemoteMarkdownImages,
                                    PreferenceKey.loadRemoteMarkdownImages.rawValue, store: defaults)
        preference.wrappedValue = false
        let store = FileContentStore()
        store.show(directory: repo.url, path: "README.md")
        await store.readTask?.value
        let host = NSHostingView(rootView: FileContentView(store: store, path: "README.md", findRequest: nil)
            .environment(\.folder, repo.url)
            .environment(\.markdownImageSession, session)
            .defaultAppStorage(defaults))
        let window = makeWindow(host)
        defer { window.close() }
        try await waitForPreview { self.reader(in: host)?.string.contains(MarkdownImageFailure.disabled.message) == true }
        XCTAssertEqual(MarkdownImageURLProtocol.requestCount(for: path), 0)
        preference.wrappedValue = true
        try await waitForPreview { self.reader(in: host)?.string.contains(MarkdownImageFailure.accessDenied.message) == true }
        let text = try XCTUnwrap(reader(in: host))
        let range = (text.string as NSString).range(of: String(localized: "Retry"))
        guard range.location != NSNotFound else { return XCTFail("The failed image should offer to retry") }
        let storage = try XCTUnwrap(text.textStorage)
        let link = try XCTUnwrap(storage.attribute(.link, at: range.location, effectiveRange: nil))
        XCTAssertEqual(text.delegate?.textView?(text, clickedOnLink: link, at: range.location), true)
        try await waitForPreview { self.reader(in: host)?.string.contains("\u{FFFC}") == true }
        XCTAssertEqual(MarkdownImageURLProtocol.requestCount(for: path), 2)
        preference.wrappedValue = false
        try await waitForPreview { self.reader(in: host)?.string.contains(MarkdownImageFailure.disabled.message) == true }
        XCTAssertEqual(MarkdownImageURLProtocol.requestCount(for: path), 2)
    }

    func testMarkdownPlaysRepositoryGIFAndRemoteWebP() async throws {
        let repo = try await TestRepository.create()
        defer { repo.remove() }
        try repo.write("README.md", "![GIF](/frames.gif)\n\n![WebP](\(imageURL("/frames.webp")))")
        let gif = try XCTUnwrap(Data(base64Encoded: "R0lGODlhDAAIAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwECAAAh+QQAEAAAACwAAAAADAAIAAAIEgABCBxIsKDBgwgTKlzIsGHBgAAh+QQBGAABACwAAAAADAAIAIEAAP8AAAAAAAAAAAAIEgABCBxIsKDBgwgTKlzIsGHBgAA7"))
        try gif.write(to: repo.url.appendingPathComponent("frames.gif"))
        let session = imageSession()
        defer { session.invalidateAndCancel() }
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FileContentStore()
        store.show(directory: repo.url, path: "README.md")
        await store.readTask?.value
        let host = NSHostingView(rootView: FileContentView(store: store, path: "README.md", findRequest: nil)
            .environment(\.folder, repo.url)
            .environment(\.markdownImageSession, session)
            .defaultAppStorage(defaults))
        let window = makeWindow(host)
        defer { window.close() }
        window.orderFront(nil)
        try await waitForPreview {
            guard let text = self.reader(in: host), let storage = text.textStorage else { return false }
            text.animatesImages = true
            text.display()
            var advancingImages = 0
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownAnimatedImageCell, cell.frameIndex > 0 {
                    advancingImages += 1
                }
            }
            return advancingImages == 2
        }
    }

    func testLazyRemotePictureFallbackSkipsUnusedRequests() async throws {
        let repo = try await TestRepository.create()
        defer { repo.remove() }
        let id = UUID().uuidString
        let primaryPath = "/ok-dark-\(id).png"
        let skippedPath = "/unused-fallback-\(id).png"
        let missingPath = "/missing-\(id).png"
        let usedPath = "/used-fallback-\(id).png"
        try repo.write("primary.md", """
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="\(imageURL(primaryPath))">
          <img src="\(imageURL(skippedPath))" alt="Primary">
        </picture>
        """)
        try repo.write("fallback.md", """
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="\(imageURL(missingPath))">
          <img src="\(imageURL(usedPath))" alt="Fallback">
        </picture>
        """)
        let session = imageSession()
        defer { session.invalidateAndCancel() }
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        for (file, expectedAttachments) in [("primary.md", 1), ("fallback.md", 1)] {
            let store = FileContentStore()
            store.show(directory: repo.url, path: file)
            await store.readTask?.value
            let host = NSHostingView(rootView: FileContentView(store: store, path: file, findRequest: nil)
                .environment(\.folder, repo.url)
                .environment(\.colorScheme, .dark)
                .environment(\.markdownImageSession, session)
                .defaultAppStorage(defaults))
            let window = makeWindow(host)
            defer { window.close() }
            try await waitForPreview {
                guard let storage = self.reader(in: host)?.textStorage else { return false }
                var count = 0
                storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                    if ((value as? NSTextAttachment)?.attachmentCell as? NSTextAttachmentCell)?.image != nil { count += 1 }
                }
                return count == expectedAttachments
            }
        }
        XCTAssertEqual(MarkdownImageURLProtocol.requestCount(for: primaryPath), 1)
        XCTAssertEqual(MarkdownImageURLProtocol.requestCount(for: skippedPath), 0)
        XCTAssertEqual(MarkdownImageURLProtocol.requestCount(for: missingPath), 1)
        XCTAssertEqual(MarkdownImageURLProtocol.requestCount(for: usedPath), 1)
    }

    func testImagePlaceholderSizingForExplicitInlineAndBlockImages() {
        let explicit = MarkdownImage(source: "a.png", alt: "Explicit", width: "200", height: "100")
        XCTAssertEqual(explicit.placeholderSize(availableWidth: 500, inline: false), CGSize(width: 200, height: 100))
        XCTAssertEqual(explicit.placeholderSize(availableWidth: 100, inline: false), CGSize(width: 100, height: 50))

        let smallWidth = MarkdownImage(source: "icon.png", alt: "Icon", width: "80")
        XCTAssertEqual(smallWidth.placeholderSize(availableWidth: 500, inline: false), CGSize(width: 80, height: 80))
        XCTAssertEqual(smallWidth.placeholderSize(availableWidth: 500, inline: true), CGSize(width: 80, height: 28))

        let wideWidth = MarkdownImage(source: "banner.png", alt: "Banner", width: "400")
        XCTAssertEqual(wideWidth.placeholderSize(availableWidth: 500, inline: false), CGSize(width: 400, height: 225))

        let badgeHeight = MarkdownImage(source: "badge.svg", alt: "Badge", height: "20")
        XCTAssertEqual(badgeHeight.placeholderSize(availableWidth: 500, inline: true), CGSize(width: 72, height: 20))

        let tallHeight = MarkdownImage(source: "tall.png", alt: "Tall", height: "90")
        XCTAssertEqual(tallHeight.placeholderSize(availableWidth: 500, inline: false), CGSize(width: 160, height: 90))

        let inlineAuto = MarkdownImage(source: "status.svg", alt: "Build Status")
        let inlineSize = inlineAuto.placeholderSize(availableWidth: 500, inline: true)
        XCTAssertEqual(inlineSize.height, 22)
        XCTAssertGreaterThanOrEqual(inlineSize.width, 64)
        XCTAssertLessThanOrEqual(inlineSize.width, 160)

        let blockAuto = MarkdownImage(source: "shot.png", alt: "Screenshot")
        XCTAssertEqual(blockAuto.placeholderSize(availableWidth: 500, inline: false), CGSize(width: 480, height: 240))
        XCTAssertEqual(blockAuto.placeholderSize(availableWidth: 320, inline: false), CGSize(width: 320, height: 180))
    }

    func testScrollPositionStaysAnchoredWhenImageAboveViewportLoads() async throws {
        let repo = try await TestRepository.create()
        defer { repo.remove() }
        let delayedPath = "/delayed-\(UUID().uuidString).png"
        defer { MarkdownImageURLProtocol.release(path: delayedPath) }
        let bodyLines = (1...40).map { "Paragraph line \($0) with enough text to occupy vertical space." }.joined(separator: "\n\n")
        try repo.write("README.md", """
        ![Top Banner](\(imageURL(delayedPath)))

        \(bodyLines)

        ## Bottom Anchor

        Target line for scroll verification.
        """)
        let session = imageSession()
        defer { session.invalidateAndCancel() }
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FileContentStore()
        store.show(directory: repo.url, path: "README.md")
        await store.readTask?.value
        let host = NSHostingView(rootView: FileContentView(store: store, path: "README.md", findRequest: nil)
            .environment(\.folder, repo.url)
            .environment(\.markdownImageSession, session)
            .defaultAppStorage(defaults))
        let window = makeWindow(host)
        defer { window.close() }
        window.layoutIfNeeded()

        try await waitForPreview {
            guard let text = self.reader(in: host), let storage = text.textStorage,
                  text.string.contains("Target line for scroll verification.") else { return false }
            var hasPlaceholder = false
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if (value as? NSTextAttachment)?.attachmentCell is MarkdownImagePlaceholderCell { hasPlaceholder = true }
            }
            return hasPlaceholder
        }

        let text = try XCTUnwrap(reader(in: host))
        let scroll = try XCTUnwrap(text.enclosingScrollView)
        let layoutManager = try XCTUnwrap(text.layoutManager)
        let textContainer = try XCTUnwrap(text.textContainer)
        layoutManager.ensureLayout(for: textContainer)
        let targetRange = (text.string as NSString).range(of: "Paragraph line 25")
        XCTAssertNotEqual(targetRange.location, NSNotFound)
        let beforeGlyph = layoutManager.glyphIndexForCharacter(at: targetRange.location)
        let beforeRect = layoutManager.lineFragmentRect(forGlyphAt: beforeGlyph, effectiveRange: nil)
        let scrollBeforeY = max(1, beforeRect.minY + text.textContainerOrigin.y)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scrollBeforeY))
        scroll.reflectScrolledClipView(scroll.contentView)
        let screenOffsetBefore = (beforeRect.minY + text.textContainerOrigin.y) - scroll.contentView.bounds.origin.y

        MarkdownImageURLProtocol.release(path: delayedPath)
        try await waitForPreview {
            guard let storage = text.textStorage else { return false }
            var loaded = false
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                let cell = (value as? NSTextAttachment)?.attachmentCell
                if !(cell is MarkdownImagePlaceholderCell), (cell as? NSTextAttachmentCell)?.image != nil {
                    loaded = true
                }
            }
            return loaded
        }

        layoutManager.ensureLayout(for: textContainer)
        let afterRange = (text.string as NSString).range(of: "Paragraph line 25")
        let afterGlyph = layoutManager.glyphIndexForCharacter(at: afterRange.location)
        let afterRect = layoutManager.lineFragmentRect(forGlyphAt: afterGlyph, effectiveRange: nil)
        let screenOffsetAfter = (afterRect.minY + text.textContainerOrigin.y) - scroll.contentView.bounds.origin.y
        XCTAssertLessThan(scroll.contentView.bounds.origin.y, scrollBeforeY - 150)
        XCTAssertEqual(screenOffsetAfter, screenOffsetBefore, accuracy: 2.0)
    }

    private func makeDefaults(loadRemoteImages: Bool = true) throws -> (defaults: UserDefaults, name: String) {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(loadRemoteImages, forKey: PreferenceKey.loadRemoteMarkdownImages.rawValue)
        return (defaults, name)
    }

    private func imageURL(_ path: String) -> URL { URL(string: "https://markdown-preview.test" + path)! }

    private func imageSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MarkdownImageURLProtocol.self]
        configuration.timeoutIntervalForResource = 4
        return URLSession(configuration: configuration)
    }

    private func makeWindow(_ host: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return window
    }

    private func waitForPreview(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("The Markdown preview did not reach the expected state", file: file, line: line)
        throw CocoaError(.fileReadUnknown)
    }

    private func reader(in view: NSView) -> MarkdownTextView? {
        if let text = view as? MarkdownTextView { return text }
        for child in view.subviews {
            if let text = reader(in: child) { return text }
        }
        return nil
    }
}

private final class MarkdownImageURLProtocol: URLProtocol, @unchecked Sendable {
    private static let counts = Mutex([String: Int]())
    private static let gates = Mutex([String: DispatchSemaphore]())
    private static let released = Mutex(Set<String>())
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAEUlEQVR4nGNQyd74H4YZkDkApscNe2Rl3AgAAAAASUVORK5CYII=")!
    private static let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 56 20"><rect width="56" height="20" fill="blue"/></svg>"#.utf8)

    static func requestCount(for path: String) -> Int { counts.withLock { $0[path, default: 0] } }

    static func release(path: String) {
        released.withLock { _ = $0.insert(path) }
        if let semaphore = gates.withLock({ $0.removeValue(forKey: path) }) {
            semaphore.signal()
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "markdown-preview.test" }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path()
        let count = Self.counts.withLock { counts in
            counts[path, default: 0] += 1
            return counts[path, default: 0]
        }
        switch path {
        case "/logo.png":
            respond(type: "image/png", data: Self.png)
        case "/badge/dynamic/json" where url.query() == "style=for-the-badge&label=Edge":
            respond(type: "image/svg+xml; charset=utf-8", data: Self.svg)
        case "/generic":
            respond(type: "application/octet-stream", data: Self.svg)
        case "/redirect":
            let destination = URL(string: "https://markdown-preview.test/generic")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": destination.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
        case "/webpage":
            respond(type: "text/html", data: Data("<html><body>Sign in</body></html>".utf8))
        case "/generic-webpage":
            let body = Data("<html><body>Sign in".utf8) + Self.svg + Data("</body></html>".utf8)
            respond(type: "application/octet-stream", data: body)
        case "/large":
            respond(type: "image/png", data: Self.png, contentLength: FileContentReader.maximumBytes + 1)
        case "/stream-large":
            respond(type: "image/png", data: Data(count: FileContentReader.maximumBytes + 1), includeContentLength: false)
        case _ where path.hasPrefix("/ok-dark-"), _ where path.hasPrefix("/used-fallback-"):
            respond(type: "image/png", data: Self.png)
        case _ where path.hasPrefix("/missing-"):
            respond(status: 404, type: "text/html")
        case "/forbidden":
            respond(status: 403, type: "text/html")
        case "/timeout":
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
        case "/frames.webp":
            let data = Data(base64Encoded: "UklGRoQAAABXRUJQVlA4WAoAAAACAAAACwAABwAAQU5JTQYAAAAAAAAAAgBBTk1GKAAAAAAAAAAAAAsAAAcAAKAAAAJWUDhMDwAAAC8LwAEABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAAsAAAcAAPAAAABWUDhMDwAAAC8LwAEABxDR//4HIqL/AQA=")!
            respond(type: "image/webp", data: data)
        case _ where path.hasPrefix("/retry-"):
            if count == 1 { respond(status: 403, type: "text/html") }
            else { respond(type: "image/png", data: Self.png) }
        case "/pending.png":
            return
        case _ where path.hasPrefix("/delayed-"):
            if Self.released.withLock({ $0.contains(path) }) {
                respond(type: "image/png", data: Self.png)
                return
            }
            let semaphore = Self.gates.withLock { gates -> DispatchSemaphore in
                let semaphore = gates[path] ?? DispatchSemaphore(value: 0)
                gates[path] = semaphore
                return semaphore
            }
            DispatchQueue.global().async {
                semaphore.wait()
                self.respond(type: "image/png", data: Self.png)
            }
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
        }
    }

    private func respond(status: Int = 200, type: String, data: Data = Data(), contentLength: Int? = nil, includeContentLength: Bool = true) {
        var headers = ["Content-Type": type]
        if includeContentLength {
            headers["Content-Length"] = String(contentLength ?? data.count)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
