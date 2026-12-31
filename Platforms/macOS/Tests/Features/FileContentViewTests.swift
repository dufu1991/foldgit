import AppKit
import Darwin
import FoldGitTestSupport
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import FoldGit

@MainActor
struct FileContentViewTests {
    @Test(arguments: ["website/assets/og.png", "website/assets/screenshots/main-en-dark@2x.webp"])
    func repositoryImageFormatsLoadAsImages(path: String) async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../", isDirectory: true).standardizedFileURL
        let store = FileContentStore()
        defer { store.hide() }
        store.show(directory: directory, path: path)
        await store.readTask?.value
        guard case .image(let image) = store.state else {
            Issue.record("File content must preview the repository image instead of rejecting its text encoding")
            return
        }
        #expect(image.pixelWidth > 0)
        #expect(image.pixelHeight > 0)
        let metadata = try #require(store.metadata)
        #expect(Int64(image.byteCount) == metadata.size)
    }

    @Test(arguments: ["png", "webp"], [1, 2])
    func imagePreviewRendersKnownColorsAtBothPixelDensities(format: String, density: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("foldgit-preview-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "preview.\(format)"
        try previewImageData(format: format).write(to: directory.appendingPathComponent(path))
        let store = FileContentStore()
        defer { store.hide() }
        store.show(directory: directory, path: path)
        await store.readTask?.value
        guard case .image(let image) = store.state else {
            Issue.record("The preview fixture must load as an image")
            return
        }
        #expect(image.pixelWidth == 640)
        #expect(image.pixelHeight == 480)
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: FileContentView(store: store, path: path, findRequest: nil)
                .environment(\.colorScheme, scheme))
            let window = makeWindow(host)
            defer { window.close() }
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width) * density,
                pixelsHigh: Int(host.bounds.height) * density, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = host.bounds.size
            var colorCounts = [0, 0, 0, 0]
            let rendered = try await waitForLayout(host) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                colorCounts = [0, 0, 0, 0]
                for y in stride(from: bitmap.pixelsHigh / 4, to: bitmap.pixelsHigh * 3 / 4, by: 8) {
                    for x in stride(from: bitmap.pixelsWide / 4, to: bitmap.pixelsWide * 3 / 4, by: 8) {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                        let red = color.redComponent, green = color.greenComponent, blue = color.blueComponent
                        if red > 0.75 && green < 0.25 && blue < 0.25 { colorCounts[0] += 1 }
                        if red < 0.25 && green > 0.75 && blue < 0.25 { colorCounts[1] += 1 }
                        if red < 0.25 && green < 0.25 && blue > 0.75 { colorCounts[2] += 1 }
                        if red > 0.75 && green > 0.75 && blue < 0.25 { colorCounts[3] += 1 }
                    }
                }
                return colorCounts.allSatisfy { $0 > 20 }
            }
            // All four fixture colors must appear; a blank canvas or placeholder cannot pass.
            #expect(rendered, "Expected all four image colors, sampled \(colorCounts)")
            #expect(!descendants(host).contains { $0 is NSTextView })
            if let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] {
                let target = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: target.appendingPathComponent("file-image-\(image.format)-\(scheme)-\(density)x.png"))
            }
        }
    }

    @Test func detailSwitchesInlineWithoutOpeningASheetOrResettingTheMode() async throws {
        let repository = try await TestRepository.create(commits: 1)
        defer { repository.remove() }
        try repository.write("guide.md", "# Guide\n\n```swift\nlet value = 1\n```\n")
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let store = FileHistoryStore()
        defer { store.deactivate() }
        store.activate(in: repository.url)
        await store.refreshTask?.value
        await store.treeTask?.value
        let host = NSHostingView(rootView: FileHistoryDetailView(store: store).environment(\.folder, repository.url).defaultAppStorage(defaults))
        let window = makeWindow(host)
        defer { window.close() }
        #expect(try await waitForLayout(host) {
            descendants(host).compactMap { $0 as? NSSegmentedControl }.isEmpty
        })
        store.selectFile("guide.md")
        await store.content.readTask?.value
        #expect(try await waitForLayout(host) {
            descendants(host).contains { $0 is MarkdownTextView }
        })
        let pickers = descendants(host).compactMap { $0 as? NSSegmentedControl }
        #expect(pickers.count == 1)
        let presentation = try #require(pickers.first)
        #expect(presentation.label(forSegment: 0) == String(localized: "Preview"))
        let preview = try #require(descendants(host).compactMap { $0 as? MarkdownTextView }.first)
        let storage = try #require(preview.textStorage)
        let range = (storage.string as NSString).range(of: "let value = 1")
        try #require(range.location != NSNotFound)
        let style = try #require(storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
        let block = try #require(style.textBlocks.first)
        for edge in [NSRectEdge.minX, .maxX, .minY, .maxY] {
            #expect(block.width(for: .padding, edge: edge) > 0)
        }
        presentation.selectedSegment = 1
        _ = presentation.sendAction(presentation.action, to: presentation.target)
        #expect(try await waitForLayout(host) {
            descendants(host).compactMap { $0 as? NSTextView }.contains { $0.string.contains("```swift") }
        })
        #expect(presentation.selectedSegment == 1)
        #expect(try await waitForLayout(host) {
            descendants(host).contains { $0 is NSTextView && ($0 as? NSTextView)?.isEditable == false }
        })
        #expect(store.detailMode == .content)
        let contentText = try #require(descendants(host).compactMap { $0 as? NSTextView }.first { !$0.isEditable })
        #expect(contentText.window === window)
        #expect(window.attachedSheet == nil)

        store.selectDetailMode(.history)
        #expect(try await waitForLayout(host) {
            contentText.window == nil
        })
        #expect(store.detailMode == .history)
        #expect(store.content.url == nil)
        #expect(window.attachedSheet == nil)
        #expect(presentation.window == nil)
        store.selectFile(nil)
        #expect(store.selectedPath == nil)
        #expect(try await waitForLayout(host) {
            descendants(host).compactMap { $0 as? NSSegmentedControl }.isEmpty
        })
    }

    @Test(arguments: [false, true]) func lineChangePopoverLoadsOnlyTheRequestedRow(long: Bool) async throws {
        let repo = try await TestRepository.create(commits: 0)
        defer { repo.remove() }
        let path = "Settings.swift"
        let suffix = long ? " // " + String(repeating: "示例代码 ", count: 80) : ""
        try repo.write(path, "let title = \"中文 😀\"\nlet count = 12\(suffix)\n")
        try await repo.commit("Set initial count")
        try repo.write(path, "let title = \"中文 😀\"\nlet count = 24\(suffix)\n")
        try await repo.commit("Update count")
        let host = NSHostingView(rootView: BlameCommitPopover(directory: repo.url, path: path, revision: nil,
            line: 2, known: nil, onJumpToCommit: { _ in }).fixedSize()
                .background(Color(nsColor: .windowBackgroundColor)))
        let window = makeWindow(host)
        defer { window.close() }
        var snapshot: NSBitmapImageRep?
        let rendered = try await waitForLayout(host) {
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
            host.cacheDisplay(in: host.bounds, to: image)
            var red = 0, green = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 5) {
                for x in stride(from: 0, to: image.pixelsWide, by: 8) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.redComponent - color.greenComponent > 0.03 { red += 1 }
                    if color.greenComponent - color.redComponent > 0.03 { green += 1 }
                }
            }
            snapshot = image
            return red > 100 && green > 100
        }
        #expect(rendered)
        #expect(host.bounds.width < 460)
        if long {
            #expect(descendants(host).compactMap { $0 as? NSScrollView }.contains {
                ($0.documentView?.bounds.width ?? 0) > $0.contentSize.width
            })
        }
        if let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] {
            let png = try #require(snapshot?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(long ? "line-change-long.png" : "line-change.png"))
        }
    }

    @Test func popoverFollowsOnlyTheInspectedLineAcrossRenamesAndStopsAtInsertion() async throws {
        let repo = try await TestRepository.create(commits: 0)
        defer { repo.remove() }
        let old = "Old.swift", path = "New.swift"
        let context = "let other = 0\nlet title = \"示例内容\"\nlet enabled = true\n"
        try repo.write(old, context)
        try await repo.commit("Create file")
        try repo.write(old, "let count = 1\n" + context)
        try await repo.commit("Add count")
        try await repo.git(["mv", old, path])
        try repo.write(path, "let count = 2\n" + context)
        try await repo.commit("Rename and change count")
        try repo.write(path, "// Header\nlet count = 2\n" + context)
        try await repo.commit("Insert unrelated header")
        try repo.write(path, "// Header\nlet count = 3\n" + context)
        try await repo.commit("Change count again")
        try repo.write(path, "// Header\nlet count = 4\n" + context)

        let history = BlameLineHistory()
        let host = NSHostingView(rootView: BlameCommitPopover(directory: repo.url, path: path, revision: nil,
            line: 2, known: nil, onJumpToCommit: { _ in Issue.record("Navigation should stay in the popover") },
            history: history).fixedSize().background(Color(nsColor: .windowBackgroundColor)))
        let window = makeWindow(host)
        defer { window.close() }
        try #require(await waitForLayout(host) { !history.loading })
        #expect(history.current?.blame.isUncommitted == true)
        #expect(!history.canGoLater)
        #expect(history.current?.change?.old?.text == "let count = 3")

        for (number, summary) in [(3, "Change count again"), (2, "Rename and change count"), (1, "Add count")] {
            try #require(history.canGoEarlier)
            history.earlier()
            try #require(await waitForLayout(host) { !history.loading })
            #expect(history.failure == nil)
            #expect(history.current?.blame.summary == summary)
            #expect(history.current?.change?.new?.text == "let count = \(number)")
            #expect(host.window === window)
            if number == 2, let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] {
                window.setContentSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("line-history.png"))
            }
        }
        #expect(history.current?.blame.originalPath == old)
        #expect(history.current?.blame.previous != nil)
        #expect(history.current?.change?.old == nil)
        #expect(!history.canGoEarlier)
        let requests = history.requestID
        history.earlier()
        history.later()
        #expect(history.current?.blame.summary == "Rename and change count")
        history.earlier()
        #expect(history.current?.blame.summary == "Add count")
        for _ in 0..<3 { history.later() }
        #expect(history.current?.blame.isUncommitted == true)
        #expect(history.requestID == requests)
        #expect(!history.canGoLater)
    }

    @Test func inspectLineMenuUsesTheClickedRowInsteadOfTheSelection() async throws {
        let source = "let first = 1\nlet second = 2\n"
        guard case .text(_, _, let layout) = try FileContentReader.decode(Data(source.utf8), plain: false) else {
            Issue.record("Invalid text fixture")
            return
        }
        let document = FileContentDocument(text: source, plain: false, layout: layout)
        var inspected: Int?
        let host = NSHostingView(rootView: FileContentTextViewer(document: document, path: "example.swift",
            fontSize: 13, wraps: false, onSelectBlame: { line, _ in inspected = line }))
        let window = makeWindow(host)
        defer { window.close() }
        try #require(await waitForLayout(host) { descendants(host).contains { $0 is FileContentTextView } })
        let text = try #require(descendants(host).compactMap { $0 as? FileContentTextView }.first)
        text.setSelectedRange(NSRange(location: 4, length: 5))
        var point: NSPoint?
        try #require(await waitForLayout(host) {
            window.displayIfNeeded()
            text.enumerateVisibleLines { number, frame, _ in
                if number == 2 { point = text.convert(NSPoint(x: 350, y: frame.midY), to: nil) }
            }
            return point != nil
        })
        let position = try #require(point)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: position, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let item = try #require(text.menu(for: event)?.item(withTitle: String(localized: "Show Changes to This Line")))
        let action = try #require(item.action)
        #expect(NSApp.sendAction(action, to: item.target, from: item))
        #expect(inspected == 2)
    }

    @Test func blameNavigationFollowsTheSelectedLineAndRestoresTheWorkingTree() async throws {
        let repo = try await TestRepository.create(commits: 0)
        defer { repo.remove() }
        let path = "Trace.swift"
        let first = "let value = 1\nlet other = 0\n"
        let second = "let value = 2\nlet other = 0\n"
        let latest = "let value = 3\nlet other = 0\n"
        for (index, contents) in [first, second, latest].enumerated() {
            try repo.write(path, contents)
            try await repo.commit("Revision \(index + 1)")
        }
        let store = FileHistoryStore()
        defer { store.deactivate() }
        store.activate(in: repo.url)
        store.openFile(path)
        await store.content.readTask?.value
        let tabs = RepositoryTabs(layout: .init(modes: [.files], selectedIndex: 0, filePaths: [path]))
        let tab = tabs.selected
        let host = NSHostingView(rootView: FileHistoryDetailView(store: store, tabs: tabs, readingPosition: tab.readingPosition)
            .environment(\.folder, repo.url))
        let window = makeWindow(host)
        defer { window.close() }
        let viewer = { self.descendants(host).compactMap { $0 as? FileContentTextView }.first }
        let gutter = { self.descendants(host).first { $0.identifier?.rawValue == "fileContentBlameGutter" } }
        let ready = { (expected: String) in
            window.displayIfNeeded()
            return viewer()?.string == expected && gutter()?.frame.width == 140
        }
        try #require(await waitForLayout(host) { viewer()?.string == latest })
        let selection = NSRange(location: 4, length: 5)
        viewer()?.setSelectedRange(selection)
        let picker = try #require(descendants(host).compactMap { $0 as? NSSegmentedControl }.first)
        picker.selectedSegment = 1
        _ = picker.sendAction(picker.action, to: picker.target)
        try #require(await waitForLayout(host) { ready(latest) })
        #expect(viewer()?.selectedRange() == selection)

        func hoverFirstLine() async throws -> NSButton? {
            let column = try #require(gutter())
            let text = try #require(viewer())
            // The gutter builds its hit targets when drawn, after TextKit lays out the visible lines.
            try #require(await waitForLayout(host) {
                window.displayIfNeeded()
                var position: NSPoint?
                text.enumerateVisibleLines { number, frame, _ in
                    guard number == 1 else { return }
                    let row = column.convert(frame, from: text)
                    position = column.convert(NSPoint(x: 12, y: row.midY), to: nil)
                }
                guard let position, let event = NSEvent.mouseEvent(with: .mouseMoved, location: position,
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0) else { return false }
                column.display()
                column.mouseMoved(with: event)
                return text.isBlameHighlighted(1)
            })
            return column.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden }
        }

        for expected in [second, first] {
            let action = try #require(try await hoverFirstLine())
            window.displayIfNeeded()
            try saveBlameSnapshot(host, name: expected == second ? "trace-start" : "trace-prior", width: 900)
            action.performClick(nil)
            try #require(await waitForLayout(host) {
                ready(expected) && viewer()?.selectedRange() == NSRange(location: 0, length: 13)
            })
            #expect(store.selectedPath == path)
            #expect(store.detailMode == .content)
        }
        #expect(try await hoverFirstLine() == nil)
        let rootStep = tab.blame.current?.id
        tabs.openFile("Other.swift", in: repo.url, using: .newTab)
        #expect(tabs.selected.blame.current == nil)
        tabs.select(tab)
        #expect(tab.blame.current?.id == rootStep)
        tab.blame.back()
        try #require(await waitForLayout(host) { ready(second) })
        tab.blame.returnToWorkingTree()
        try #require(await waitForLayout(host) { ready(latest) && viewer()?.selectedRange() == selection })
        #expect(tab.blame.current == nil)
        #expect(try String(contentsOf: repo.url.appendingPathComponent(path), encoding: .utf8) == latest)
    }

    @Test func selectedLineBlameAndGutterShareTheSourceWithoutChangingIt() async throws {
        let repository = try await TestRepository.create()
        defer { repository.remove() }
        let path = "BlameSample.swift"
        let first = "let greeting = \"你好，世界 😀\"\nlet count = 42\nlet enabled = true\n"
        try repository.write(path, first)
        try await repository.commit("Initial lines")
        let updated = first.replacingOccurrences(of: "42", with: "43")
        try repository.write(path, updated)
        try await repository.commit("Update count")
        let source = updated + "let draft = 1\n" + String(repeating: "a", count: 180)
        try repository.write(path, source)
        let store = FileContentStore()
        defer { store.hide() }
        store.show(directory: repository.url, path: path)
        await store.readTask?.value
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let viewer = { (full: Bool) in
            FileContentView(store: store, path: path, findRequest: nil, showBlame: full)
                .environment(\.folder, repository.url)
                .environment(\.locale, Locale(identifier: "zh-Hans"))
                .defaultAppStorage(defaults)
        }
        let host = NSHostingView(rootView: viewer(false))
        let window = makeWindow(host)
        defer { window.close() }
        #expect(try await waitForLayout(host) { descendants(host).contains { $0 is FileContentTextView } })
        let text = try #require(descendants(host).compactMap { $0 as? FileContentTextView }.first)
        let scroll = try #require(text.enclosingScrollView)
        let gutter = try #require(descendants(host).first { $0.identifier?.rawValue == "fileContentBlameGutter" })
        let numbers = try #require(descendants(host).first { $0.identifier?.rawValue == "fileContentLineNumbers" })
        #expect(gutter.frame.width == 0)
        #expect(text.inlineBlame == nil)
        text.setSelectedRange((source as NSString).range(of: "greeting"))
        let selected = (source as NSString).range(of: "count")
        text.setSelectedRange(selected)
        #expect(try await waitForLayout(host) {
            window.displayIfNeeded()
            return text.inlineBlame?.summary == "Update count" && !text.inlineRect.isEmpty
        })
        #expect(text.inlineRect.minX > 100)
        #expect(text.selectedRange() == selected)
        try saveBlameSnapshot(host, name: "inline")
        text.setSelectedRange(NSRange(location: 0, length: NSMaxRange(selected)))
        #expect(try await waitForLayout(host) { text.inlineBlame == nil && text.inlineRect.isEmpty })
        text.setSelectedRange((source as NSString).range(of: "draft"))
        #expect(try await waitForLayout(host) { text.inlineBlame?.isUncommitted == true })
        text.setSelectedRange(NSRange(location: source.utf16.count - 1, length: 0))
        #expect(try await waitForLayout(host) {
            window.displayIfNeeded()
            return text.inlineBlame?.lineNumber == 5 && text.inlineRect.isEmpty
        })
        #expect(scroll.hasHorizontalScroller)
        host.rootView = viewer(true)
        #expect(try await waitForLayout(host) {
            window.displayIfNeeded()
            return gutter.frame.width == 140 && text.inlineBlame == nil
        })
        #expect(gutter.frame.maxX == numbers.frame.minX)
        #expect(numbers.frame.maxX == scroll.frame.minX)
        #expect(text.string == source)
        #expect(text.selectedRange().location == source.utf16.count - 1)
        try saveBlameSnapshot(host, name: "gutter")
        let location = gutter.convert(NSPoint(x: 25, y: 16), to: nil)
        let hover = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        gutter.mouseMoved(with: hover)
        window.displayIfNeeded()
        #expect(text.isBlameHighlighted(1))
        #expect(!text.isBlameHighlighted(2))
        #expect(text.isBlameHighlighted(3))
        try saveBlameSnapshot(host, name: "hover")
        gutter.mouseExited(with: hover)
        #expect(!text.isBlameHighlighted(1))
        host.rootView = viewer(false)
        #expect(try await waitForLayout(host) { gutter.frame.width == 0 && text.inlineBlame?.lineNumber == 5 })
        defaults.set(true, forKey: PreferenceKey.wrapLongLines.rawValue)
        #expect(try await waitForLayout(host) {
            window.displayIfNeeded()
            return !scroll.hasHorizontalScroller && !text.inlineRect.isEmpty
        })
        #expect(text.inlineRect.maxX < scroll.contentSize.width)
        #expect(text.string == source)
        try saveBlameSnapshot(host, name: "wrapped")
    }

    private func saveBlameSnapshot(_ view: NSView, name: String, width: CGFloat = 560) throws {
        guard let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] else { return }
        let target = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let rect = NSRect(x: 0, y: view.isFlipped ? 0 : view.bounds.height - 132, width: width, height: 132)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: target.appendingPathComponent("blame-\(name).png"))
    }

    @Test func nativeFindAndCopyPreserveWhitespaceAndUnicode() async throws {
        let source = "\r\n\tlet greeting = \"中文 😀\"\r\n\r\n"
        guard case .text(_, _, let layout) = try FileContentReader.decode(Data(source.utf8), plain: false) else {
            Issue.record("Text fixture was rejected")
            return
        }
        let document = FileContentDocument(text: source, plain: false, layout: layout)
        let host = NSHostingView(rootView: FileContentTextViewer(document: document, path: "test.swift", fontSize: 13, wraps: false))
        let window = makeWindow(host)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        let text = try #require(descendants(host).compactMap { $0 as? NSTextView }.first)
        window.makeKeyAndOrderFront(nil)
        #expect(window.makeFirstResponder(text))
        text.selectAll(nil)
        #expect(text.selectedRange() == NSRange(location: 0, length: source.utf16.count))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let types = text.writablePasteboardTypes
        #expect(text.writeSelection(to: pasteboard, types: types))
        #expect(types.contains { pasteboard.string(forType: $0) == source })
        host.rootView = FileContentTextViewer(document: document, path: "test.swift", fontSize: 13, wraps: false, findRequest: UUID())
        for _ in 0..<100 {
            if text.enclosingScrollView?.isFindBarVisible == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(text.enclosingScrollView?.isFindBarVisible == true)
        #expect(text.textLayoutManager != nil)
    }

    @Test func nativeViewerUsesTextKit2AndPreservesSelectionAcrossStyleUpdates() async throws {
        let document = FileContentDocument(text: "let greeting = \"中文 😀\"\n// 完整内容\n", plain: false)
        let host = NSHostingView(rootView: FileContentTextViewer(document: document, path: "test.swift", fontSize: 13, wraps: true))
        let window = makeWindow(host)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let text = try #require(descendants(host).compactMap { $0 as? NSTextView }.first)
        #expect(text.textLayoutManager != nil)
        #expect(!text.isEditable)
        #expect(text.isSelectable)
        #expect(text.string == document.text)
        #expect(text.textContainer?.widthTracksTextView == true)
        #expect(text.enclosingScrollView?.hasVerticalScroller == true)
        let selection = (document.text as NSString).range(of: "中文 😀")
        text.setSelectedRange(selection)
        #expect((text.string as NSString).substring(with: text.selectedRange()) == "中文 😀")
        let keywordColor = try #require(text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(keywordColor != .textColor)
        let scroll = try #require(text.enclosingScrollView)
        let lineNumbers = try #require(scroll.superview?.subviews.first { $0.identifier?.rawValue == "fileContentLineNumbers" })
        #expect(!scroll.hasVerticalRuler)
        #expect(!scroll.rulersVisible)
        #expect(lineNumbers.frame.width >= 38)
        #expect(lineNumbers.frame.maxX <= scroll.frame.minX + 1)
        #expect(text.usesFindBar)
        host.rootView = FileContentTextViewer(document: document, path: "test.swift", fontSize: 16, wraps: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(text.selectedRange() == selection)
        #expect(text.font?.pointSize == 16)
        #expect(text.textContainer?.widthTracksTextView == false)
        #expect(text.enclosingScrollView?.hasHorizontalScroller == true)
        #expect(text.textLayoutManager != nil)
    }

    @Test func sourceTabRestoresItsScrollPositionWithoutReplayingAnOldLineJump() async throws {
        let position = FileReadingPosition()
        let document = FileContentDocument(text: String(repeating: "let value = 1\n", count: 600),
                                           plain: true, layout: .init(lineCount: 601, maximumColumns: 13))
        let jump = FileLineJumpRequest(path: "test.swift", line: 1)
        let viewer = FileContentTextViewer(document: document, path: "test.swift", fontSize: 13, wraps: false,
                                           lineJumpRequest: jump, readingPosition: position)
        let host = NSHostingView(rootView: AnyView(viewer))
        let window = makeWindow(host)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        let scroll = try #require(descendants(host).compactMap { $0 as? NSTextView }.first?.enclosingScrollView)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 840))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.rootView = AnyView(EmptyView())
        #expect(try await waitForLayout(host) { position.origin.y > 800 })
        host.rootView = AnyView(viewer)
        #expect(try await waitForLayout(host) {
            let restored = descendants(host).compactMap { $0 as? NSTextView }.first?.enclosingScrollView
            return (restored?.contentView.bounds.origin.y ?? 0) > 800
        })
    }

    @Test func newDocumentReplacesTextAndCancelsPreviousHighlighting() async throws {
        let first = FileContentDocument(text: String(repeating: "let first = 123 // comment\n", count: 10_000), plain: false)
        let second = FileContentDocument(text: "plain content", plain: true)
        let host = NSHostingView(rootView: FileContentTextViewer(document: first, path: "first.swift", fontSize: 13, wraps: false))
        let window = makeWindow(host)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        host.rootView = FileContentTextViewer(document: second, path: "second.txt", fontSize: 13, wraps: false)
        try await Task.sleep(for: .milliseconds(200))
        let text = try #require(descendants(host).compactMap { $0 as? NSTextView }.first)
        #expect(text.string == second.text)
        #expect(text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .textColor)
        #expect(text.textLayoutManager != nil)
    }

    @Test func largeDocumentsRenderAndScrollWithoutReplacingTheTextKitEngine() async throws {
        let line = "let value = 123 // " + String(repeating: "a", count: 109) + "\n"
        for (size, plain, wraps) in [(FileContentReader.automaticLimit, false, false),
                                     (FileContentReader.automaticLimit, false, true),
                                     (FileContentReader.maximumBytes, true, false)] {
            let source = String(String(repeating: line, count: size / line.utf8.count).prefix(size))
            let document = FileContentDocument(text: source, plain: plain, layout: .init(lineCount: size / line.utf8.count + 1, maximumColumns: 128))
            let before = residentBytes()
            let clock = ContinuousClock()
            let started = clock.now
            let host = NSHostingView(rootView: FileContentTextViewer(document: document, path: "large.swift", fontSize: 13, wraps: wraps))
            let window = makeWindow(host)
            host.layoutSubtreeIfNeeded()
            let firstLayout = started.duration(to: clock.now)
            let text = try #require(descendants(host).compactMap { $0 as? NSTextView }.first)
            #expect(text.string == source)
            #expect(text.textLayoutManager != nil)
            let scrollStarted = clock.now
            text.scrollRangeToVisible(NSRange(location: text.string.utf16.count - 1, length: 1))
            host.layoutSubtreeIfNeeded()
            let scrollTime = scrollStarted.duration(to: clock.now)
            #expect(text.selectedRange().length == 0)
            #expect(text.textLayoutManager != nil)
            text.setSelectedRange(NSRange(location: 0, length: text.string.utf16.count))
            #expect((text.string as NSString).substring(with: text.selectedRange()) == source)
            try await Task.sleep(for: .milliseconds(200))
            #expect(firstLayout < .seconds(1))
            print("File content benchmark: \(source.utf8.count) bytes, wraps \(wraps), first layout \(firstLayout), scroll to end \(scrollTime), resident growth \(residentBytes() - before) bytes")
            if let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] {
                let directory = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                text.setSelectedRange(NSRange(location: 0, length: 0))
                text.scrollRangeToVisible(NSRange(location: 0, length: 1))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: directory.appendingPathComponent("file-content-\(size)-\(wraps).png"))
            }
            window.close()
        }
    }

    @Test func contentBrowserRendersInBothAppearances() async throws {
        let repository = try await TestRepository.create(commits: 0)
        defer { repository.remove() }
        try repository.write("Example.swift", "import Foundation\n\n// 工作区内容\nlet greeting = \"你好，世界 😀\"\nlet count = 42\n")
        let store = FileHistoryStore()
        store.activate(in: repository.url)
        await store.refreshTask?.value
        await store.treeTask?.value
        store.selectDetailMode(.content)
        store.selectFile("Example.swift")
        await store.content.readTask?.value
        for scheme in [ColorScheme.light, .dark] {
            let root = HStack(spacing: 0) {
                RepositoryFileTreeView(store: store).frame(width: 280)
                Divider()
                FileHistoryDetailView(store: store)
            }
            .environment(\.folder, repository.url)
            .environment(\.colorScheme, scheme)
            .frame(width: 960, height: 640)
            let host = NSHostingView(rootView: root)
            let window = makeWindow(host)
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let code = try #require(descendants(host).compactMap { $0 as? NSTextView }.first { $0.string.contains("let greeting") })
            for _ in 0..<100 {
                if let color = code.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                   color != .textColor { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(descendants(host).compactMap { $0 as? NSTextView }.contains { $0.string.contains("let greeting") })
            #expect(descendants(host).compactMap { $0 as? NSSegmentedControl }.contains {
                $0.segmentCount == 2 && $0.label(forSegment: 1) == String(localized: "Blame")
            })
            if let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                var coloredPixels = 0
                for y in stride(from: 0, to: min(bitmap.pixelsHigh, 500), by: 2) {
                    for x in stride(from: bitmap.pixelsWide / 2, to: bitmap.pixelsWide, by: 2) {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                        if max(color.redComponent, color.greenComponent, color.blueComponent)
                            - min(color.redComponent, color.greenComponent, color.blueComponent) > 0.15 { coloredPixels += 1 }
                    }
                }
                #expect(coloredPixels > 20)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let directory = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: directory.appendingPathComponent("file-content-browser-\(scheme).png"))
            }
            window.close()
        }
        store.deactivate()
    }

    @Test func svgLoadsAsTextWithPreviewKindAndTogglesBetweenPreviewAndSource() async throws {
        let repository = try await TestRepository.create(commits: 1)
        defer { repository.remove() }
        let svgSource = #"<svg xmlns="http://www.w3.org/2000/svg" width="240" height="240"><rect width="240" height="240" fill="rgb(255, 0, 0)"/></svg>"#
        try repository.write("icon.svg", svgSource)

        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let store = FileHistoryStore()
        defer { store.deactivate() }
        store.activate(in: repository.url)
        await store.refreshTask?.value
        await store.treeTask?.value

        store.selectFile("icon.svg")
        await store.content.readTask?.value
        guard case .text(let document) = store.content.state else {
            Issue.record("SVG files must load as text so source view and blame stay available")
            return
        }
        #expect(document.text == svgSource)
        #expect(store.content.previewKind(for: "icon.svg") == .svg)

        let host = NSHostingView(rootView: FileHistoryDetailView(store: store).environment(\.folder, repository.url).defaultAppStorage(defaults))
        let window = makeWindow(host)
        defer { window.close() }

        let picker = try #require(await { () -> NSSegmentedControl? in
            _ = try await waitForLayout(host) {
                descendants(host).compactMap { $0 as? NSSegmentedControl }.contains {
                    $0.segmentCount == 3 && $0.label(forSegment: 0) == String(localized: "Preview")
                }
            }
            return descendants(host).compactMap { $0 as? NSSegmentedControl }.first {
                $0.segmentCount == 3 && $0.label(forSegment: 0) == String(localized: "Preview")
            }
        }())

        // Preview mode renders the red SVG without an NSTextView.
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width),
            pixelsHigh: Int(host.bounds.height), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = host.bounds.size
        var redPixels = 0
        let renderedSVG = try await waitForLayout(host) {
            window.displayIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
            redPixels = 0
            for y in stride(from: bitmap.pixelsHigh / 4, to: bitmap.pixelsHigh * 3 / 4, by: 8) {
                for x in stride(from: bitmap.pixelsWide / 4, to: bitmap.pixelsWide * 3 / 4, by: 8) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.redComponent > 0.75 && color.greenComponent < 0.25 && color.blueComponent < 0.25 {
                        redPixels += 1
                    }
                }
            }
            return redPixels > 20 && !descendants(host).contains { $0 is NSTextView }
        }
        #expect(renderedSVG, "Expected red SVG preview pixels, sampled \(redPixels)")

        // Switch inline to Source Code mode.
        picker.selectedSegment = 1
        _ = picker.sendAction(picker.action, to: picker.target)
        #expect(try await waitForLayout(host) {
            window.displayIfNeeded()
            return descendants(host).contains { $0 is NSTextView }
        })
    }

    @Test func malformedSVGShowsUnavailableMessageAndSourceFallback() async throws {
        let brokenSVG = #"<svg xmlns="http://www.w3.org/2000/svg"><rect"#
        let document = FileContentDocument(text: brokenSVG, plain: false)
        guard case .failed(let message) = await FileSVGPreviewView.decode(document) else {
            Issue.record("Malformed SVG must decode as failed")
            return
        }
        #expect(!message.isEmpty)

        let repository = try await TestRepository.create(commits: 1)
        defer { repository.remove() }
        try repository.write("broken.svg", brokenSVG)

        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let store = FileHistoryStore()
        defer { store.deactivate() }
        store.activate(in: repository.url)
        await store.refreshTask?.value
        await store.treeTask?.value

        store.selectFile("broken.svg")
        await store.content.readTask?.value
        #expect(store.content.previewKind(for: "broken.svg") == .svg)

        let host = NSHostingView(rootView: FileHistoryDetailView(store: store).environment(\.folder, repository.url).defaultAppStorage(defaults))
        let window = makeWindow(host)
        defer { window.close() }

        let picker = try #require(await { () -> NSSegmentedControl? in
            _ = try await waitForLayout(host) {
                window.displayIfNeeded()
                return descendants(host).compactMap { $0 as? NSSegmentedControl }.contains {
                    $0.segmentCount == 3 && $0.label(forSegment: 0) == String(localized: "Preview")
                }
            }
            return descendants(host).compactMap { $0 as? NSSegmentedControl }.first {
                $0.segmentCount == 3 && $0.label(forSegment: 0) == String(localized: "Preview")
            }
        }())

        // The error view renders selectable error description text without falling back to an NSTextView.
        #expect(try await waitForLayout(host) {
            window.displayIfNeeded()
            return !descendants(host).contains { $0 is NSTextView }
                && descendants(host).contains { String(describing: type(of: $0)) == "AppKitTextInteractionView" }
        })

        // Switching to Source Code renders the raw malformed SVG text cleanly.
        picker.selectedSegment = 1
        _ = picker.sendAction(picker.action, to: picker.target)
        #expect(try await waitForLayout(host) {
            window.displayIfNeeded()
            return descendants(host).compactMap { $0 as? NSTextView }.contains { $0.string == brokenSVG }
        })
    }

    @Test func unavailableViewsRenderAndTransitionForBinaryEncodingLargeAndSymlink() async throws {
        // 1. Verify exact action matrix rendered by FileUnavailableView for every restriction.
        let regularDetails = FileUnavailableDetails(
            fileSize: 13_100_000, typeDescription: "ZIP archive",
            symlinkTarget: nil, resolvedInRepoPath: nil,
            targetExists: true, targetIsDirectory: false, supportsQuickLook: true
        )
        let inRepoSymlinkDetails = FileUnavailableDetails(
            fileSize: 8, typeDescription: nil,
            symlinkTarget: "real.txt", resolvedInRepoPath: "real.txt",
            targetExists: true, targetIsDirectory: false, supportsQuickLook: true
        )
        let brokenSymlinkDetails = FileUnavailableDetails(
            fileSize: 12, typeDescription: nil,
            symlinkTarget: "missing.txt", resolvedInRepoPath: nil,
            targetExists: false, targetIsDirectory: false, supportsQuickLook: false
        )

        #expect(FileUnavailableView.actionRows(for: .binary, details: regularDetails, hasQuickLook: true, hasOpenTarget: false) == [
            [.openDefault(prominent: true), .quickLook, .showInFinder(prominent: false)],
            [.openHex, .openText],
        ])
        #expect(FileUnavailableView.actionRows(for: .encoding, details: regularDetails, hasQuickLook: true, hasOpenTarget: false) == [
            [.openDefault(prominent: true), .openWithEncoding, .showInFinder(prominent: false)],
            [.openText, .openHex],
        ])
        #expect(FileUnavailableView.actionRows(for: .tooLarge, details: regularDetails, hasQuickLook: true, hasOpenTarget: false) == [
            [.previewBeginning, .openDefault(prominent: false), .showInFinder(prominent: false)],
            [.quickLook, .openHex],
        ])
        for reason in [FileContentRestriction.tooManyLines, .lineTooLong] {
            #expect(FileUnavailableView.actionRows(for: reason, details: regularDetails, hasQuickLook: true, hasOpenTarget: false) == [
                [.previewBeginning, .openDefault(prominent: false), .quickLook, .showInFinder(prominent: false)],
            ])
        }
        #expect(FileUnavailableView.actionRows(for: .imageTooLarge, details: regularDetails, hasQuickLook: true, hasOpenTarget: false) == [
            [.openDefault(prominent: true), .quickLook, .showInFinder(prominent: false)],
        ])
        #expect(FileUnavailableView.actionRows(for: .notRegular, details: inRepoSymlinkDetails, hasQuickLook: true, hasOpenTarget: true) == [
            [.openTarget("real.txt"), .openDefault(prominent: false), .showInFinder(prominent: false)],
        ])
        #expect(FileUnavailableView.actionRows(for: .notRegular, details: brokenSymlinkDetails, hasQuickLook: true, hasOpenTarget: true) == [
            [.showInFinder(prominent: true)],
        ])

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("foldgit-unavailable-ui-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let binaryURL = root.appendingPathComponent("data.bin")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02, 0x03]).write(to: binaryURL)
        let legacyURL = root.appendingPathComponent("legacy.txt")
        try #require("中文测试\n".data(using: FileTextEncoding.gb18030.stringEncoding)).write(to: legacyURL)
        let bigURL = root.appendingPathComponent("big.log")
        try Data(String(repeating: "line of text\n", count: 850_000).utf8).write(to: bigURL)
        let targetURL = root.appendingPathComponent("real.txt")
        try Data("target content\n".utf8).write(to: targetURL)
        let linkURL = root.appendingPathComponent("alias.link")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)

        func hasNonUniformPixels(_ bitmap: NSBitmapImageRep) -> Bool {
            guard let first = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) else { return false }
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 6) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 6) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if abs(color.redComponent - first.redComponent) > 0.05
                        || abs(color.greenComponent - first.greenComponent) > 0.05
                        || abs(color.blueComponent - first.blueComponent) > 0.05 {
                        return true
                    }
                }
            }
            return false
        }

        func snapshotIfRequested(_ host: NSView, _ window: NSWindow, name: String) throws -> NSBitmapImageRep {
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] {
                let target = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: target.appendingPathComponent(name))
            }
            return bitmap
        }

        let store = FileContentStore()
        defer { store.hide() }

        // 2. Render each unavailable state in light & dark at compact width (360×500).
        let scenarios: [(path: String, savePrefix: String?)] = [
            ("data.bin", "unavailable-binary"),
            ("legacy.txt", nil),
            ("big.log", nil),
            ("alias.link", nil),
        ]
        var openedTarget: String?
        let openAction = OpenWorkspaceFileAction(directory: root) { path, _ in openedTarget = path }

        for scenario in scenarios {
            store.show(directory: root, path: scenario.path)
            await store.readTask?.value
            for scheme in [ColorScheme.light, .dark] {
                let host = NSHostingView(rootView: FileContentView(store: store, path: scenario.path, findRequest: nil)
                    .environment(\.folder, root)
                    .environment(\.openWorkspaceFile, openAction)
                    .environment(\.colorScheme, scheme)
                    .frame(width: 360, height: 500)
                    .background(Color(nsColor: .textBackgroundColor)))
                let window = makeWindow(host)
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.setContentSize(NSSize(width: 360, height: 500))
                defer { window.close() }
                var renderedBitmap: NSBitmapImageRep?
                let ready = try await waitForLayout(host) {
                    window.displayIfNeeded()
                    host.layoutSubtreeIfNeeded()
                    guard host.fittingSize.height > 100,
                          let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
                    host.cacheDisplay(in: host.bounds, to: rep)
                    renderedBitmap = rep
                    return hasNonUniformPixels(rep)
                }
                #expect(ready, "Expected rendered content for \(scenario.path) in \(scheme)")
                #expect(host.fittingSize.width <= 360)
                #expect(host.fittingSize.height <= 500)
                if let prefix = scenario.savePrefix, let rep = renderedBitmap,
                   let output = ProcessInfo.processInfo.environment["FILE_HISTORY_SNAPSHOT_DIRECTORY"] {
                    let target = URL(fileURLWithPath: output)
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    let png = try #require(rep.representation(using: .png, properties: [:]))
                    try png.write(to: target.appendingPathComponent("\(prefix)-\(scheme).png"))
                }
            }
        }

        // Verify symlink resolution & openWorkspaceFile action.
        #expect(store.unavailableDetails?.resolvedInRepoPath == "real.txt")
        if let target = store.unavailableDetails?.resolvedInRepoPath {
            #expect(openAction(target))
        }
        #expect(openedTarget == "real.txt")

        // 3. Verify real FileContentView transitions across Hex, Forced Text, Overview, Encoding, and Prefix Preview.
        let host = NSHostingView(rootView: FileContentView(store: store, path: "data.bin", findRequest: nil)
            .environment(\.folder, root)
            .frame(width: 680, height: 480)
            .background(Color(nsColor: .textBackgroundColor)))
        let window = makeWindow(host)
        window.setContentSize(NSSize(width: 680, height: 480))
        defer { window.close() }

        store.show(directory: root, path: "data.bin")
        await store.readTask?.value
        guard case .unavailable(.binary) = store.state else {
            Issue.record("Expected binary unavailable state")
            return
        }

        store.loadHex(offset: 0)
        await store.readTask?.value
        try #require(await waitForLayout(host) {
            window.displayIfNeeded()
            return descendants(host).compactMap { $0 as? NSTextView }.contains {
                $0.string.contains("89 50 4E 47")
            }
        })
        _ = try snapshotIfRequested(host, window, name: "unavailable-hex.png")

        store.loadForcedText()
        await store.readTask?.value
        try #require(await waitForLayout(host) {
            window.displayIfNeeded()
            return descendants(host).compactMap { $0 as? FileContentTextView }.contains {
                !$0.string.contains("\0") && $0.string.contains("\u{FFFD}")
            }
        })

        store.returnToOverview()
        await store.readTask?.value
        try #require(await waitForLayout(host) {
            window.displayIfNeeded()
            return !descendants(host).contains { $0 is NSTextView }
        })

        // Legacy GB18030 file -> loadWithEncoding(.gb18030)
        host.rootView = FileContentView(store: store, path: "legacy.txt", findRequest: nil)
            .environment(\.folder, root)
            .frame(width: 680, height: 480)
            .background(Color(nsColor: .textBackgroundColor))
        store.show(directory: root, path: "legacy.txt")
        await store.readTask?.value
        store.loadWithEncoding(.gb18030)
        await store.readTask?.value
        try #require(await waitForLayout(host) {
            window.displayIfNeeded()
            return descendants(host).compactMap { $0 as? FileContentTextView }.contains {
                $0.string == "中文测试\n"
            }
        })

        // Oversized >10 MiB file -> loadPrefixPreview()
        host.rootView = FileContentView(store: store, path: "big.log", findRequest: nil)
            .environment(\.folder, root)
            .frame(width: 680, height: 480)
            .background(Color(nsColor: .textBackgroundColor))
        store.show(directory: root, path: "big.log")
        await store.readTask?.value
        store.loadPrefixPreview()
        await store.readTask?.value
        try #require(await waitForLayout(host) {
            window.displayIfNeeded()
            return descendants(host).compactMap { $0 as? FileContentTextView }.contains {
                $0.string.hasPrefix("line of text\n")
            }
        })
    }

    private func makeWindow(_ content: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 900, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.orderBack(nil)
        return window
    }

    private func previewImageData(format: String) throws -> Data {
        if format == "webp" {
            // Lossless 640 x 480 WebP with opaque red, green, blue and yellow quadrants.
            return try #require(Data(base64Encoded:
                "UklGRloAAABXRUJQVlA4TE4AAAAvf8J3AB8gEEjaH3qN+RcQFPk/2vwHXyTATNs2IzmSIzkCPSs5ov8T8HE3Lv/xH//xH//xH//xH/8VrYl7cfmP//iP//iP//iP//ivaAE="))
        }
        let context = try #require(CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let colors = [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 1, blue: 0, alpha: 1),
                      CGColor(red: 0, green: 0, blue: 1, alpha: 1), CGColor(red: 1, green: 1, blue: 0, alpha: 1)]
        for (index, color) in colors.enumerated() {
            context.setFillColor(color)
            context.fill(CGRect(x: index % 2 * 320, y: index / 2 * 240, width: 320, height: 240))
        }
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func waitForLayout(_ host: NSView, matching condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            host.layoutSubtreeIfNeeded()
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        host.layoutSubtreeIfNeeded()
        return condition()
    }

    private func descendants(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { descendants($0) }
    }

    private func residentBytes() -> Int64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Int64(info.resident_size) : 0
    }
}
