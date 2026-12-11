import AppKit
import ImageIO
import UniformTypeIdentifiers

struct RasterImageAnimation: Sendable {
    let data: Data
    let frameCount: Int
    let loopCount: Int
    private let frameDelays: [TimeInterval]

    init?(data: Data, source: CGImageSource, type: UTType?) {
        guard type == .gif || type == .webP else { return nil }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 1 else { return nil }
        let gif = type == .gif
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let metadata = properties?[gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let frames = metadata?[gif ? kCGImagePropertyGIFFrameInfoArray : kCGImagePropertyWebPFrameInfoArray] as? [[CFString: Any]]
        let delayKey = gif ? kCGImagePropertyGIFUnclampedDelayTime : kCGImagePropertyWebPUnclampedDelayTime
        let clampedKey = gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyWebPDelayTime
        self.data = data
        self.frameCount = frameCount
        self.loopCount = metadata?[gif ? kCGImagePropertyGIFLoopCount : kCGImagePropertyWebPLoopCount] as? Int ?? 1
        self.frameDelays = frames?.map { frame in
            let delay = frame[delayKey] as? Double ?? frame[clampedKey] as? Double ?? 0.1
            return delay.isFinite && delay > 0 ? max(0.02, delay) : 0.1
        } ?? []
    }

    func delay(for frame: Int) -> TimeInterval {
        frameDelays.indices.contains(frame) ? frameDelays[frame] : 0.1
    }
}

private actor MarkdownAnimationDecoder {
    private let data: Data
    private let cachesFrames: Bool
    private var cachedFrames: [Int: CGImage] = [:]
    private lazy var source = CGImageSourceCreateWithData(data as CFData, nil)

    init(data: Data, frameCount: Int, maxPixels: Int) {
        self.data = data
        let estimatedBytes = Int64(frameCount) * Int64(maxPixels) * Int64(maxPixels) * 4
        self.cachesFrames = frameCount <= 60 && estimatedBytes <= 8 * 1024 * 1024
    }

    func frame(at index: Int, maxPixels: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if cachesFrames, let cached = cachedFrames[index] { return cached }
        guard let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        if cachesFrames { cachedFrames[index] = frame }
        return frame
    }
}

@MainActor private func visibleAttachmentRect(in view: MarkdownTextView?, at index: Int, cell: NSTextAttachmentCell?) -> NSRect? {
    guard let view, let cell, view.animatesImages, view.window?.isVisible == true,
          let storage = view.textStorage, index >= 0, index < storage.length,
          let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment,
          attachment.attachmentCell as AnyObject === cell,
          let layout = view.layoutManager, let container = view.textContainer else { return nil }
    let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
    let origin = view.textContainerOrigin
    let frame = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
    return view.visibleRect.intersects(frame) ? frame : nil
}

@MainActor final class MarkdownImagePlaceholderCell: NSTextAttachmentCell {
    let placeholderSize: NSSize
    let label: String
    let inline: Bool
    private var pulsePhase: Double = 0
    private var pulseTask: Task<Void, Never>?

    init(size: NSSize, label: String, inline: Bool) {
        self.placeholderSize = size
        self.label = label
        self.inline = inline
        super.init(textCell: "")
        setAccessibilityLabel(label.isEmpty ? String(localized: "Image") : label)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { pulseTask?.cancel() }

    override func cellSize() -> NSSize { placeholderSize }

    override func cellBaselineOffset() -> NSPoint {
        inline && placeholderSize.height <= 28 ? NSPoint(x: 0, y: -4) : .zero
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let rect = cellFrame.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width > 1, rect.height > 1 else { return }
        let radius: CGFloat = (inline || rect.height < 48) ? 4 : 8
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let pulseFactor = (1 - cos(pulsePhase)) / 2
        NSColor.labelColor.withAlphaComponent(0.08 + 0.06 * pulseFactor).setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
        path.lineWidth = 1
        path.stroke()

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        defer { NSGraphicsContext.restoreGraphicsState() }

        let isBlockCard = !inline && rect.height >= 48 && rect.width >= 60
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        if isBlockCard {
            paragraph.alignment = .center
            let showLabel = !label.isEmpty && rect.height >= 72
            let iconColor = NSColor.tertiaryLabelColor
            if let symbol = symbolImage(pointSize: min(26, max(16, rect.height * 0.2)), color: iconColor) {
                let iconSize = symbol.size
                let iconY = showLabel ? rect.midY - iconSize.height * 0.7 : rect.midY - iconSize.height / 2
                let iconRect = NSRect(x: rect.midX - iconSize.width / 2, y: iconY, width: iconSize.width, height: iconSize.height)
                symbol.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if showLabel {
                let textRect = NSRect(x: rect.minX + 12, y: rect.midY + 6, width: max(0, rect.width - 24), height: 16)
                NSString(string: label).draw(in: textRect, withAttributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                    .paragraphStyle: paragraph,
                ])
            }
        } else {
            let padding: CGFloat = 8
            var textStartX = rect.minX + padding
            if let symbol = symbolImage(pointSize: 11, color: .secondaryLabelColor) {
                let iconSize = symbol.size
                let iconRect = NSRect(x: rect.minX + padding, y: rect.midY - iconSize.height / 2,
                                      width: iconSize.width, height: iconSize.height)
                symbol.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                textStartX = iconRect.maxX + 5
            }
            if !label.isEmpty && rect.width >= 56 {
                let textWidth = max(0, rect.maxX - padding - textStartX)
                if textWidth > 4 {
                    let textRect = NSRect(x: textStartX, y: rect.midY - 7, width: textWidth, height: 14)
                    NSString(string: label).draw(in: textRect, withAttributes: [
                        .font: NSFont.systemFont(ofSize: 11),
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: paragraph,
                    ])
                }
            }
        }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {
        draw(withFrame: cellFrame, in: controlView)
        guard pulseTask == nil, let view = controlView as? MarkdownTextView,
              visibleAttachmentRect(in: view, at: characterIndex, cell: self) != nil else { return }
        pulseTask = Task { @MainActor [weak self, weak view] in
            defer { self?.pulseTask = nil }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self, let view,
                      let rect = visibleAttachmentRect(in: view, at: characterIndex, cell: self) else { return }
                self.pulsePhase += .pi / 8
                view.setNeedsDisplay(rect)
            }
        }
    }

    private func symbolImage(pointSize: CGFloat, color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }
}

@MainActor final class MarkdownAnimatedImageCell: NSTextAttachmentCell {
    var animation: RasterImageAnimation?
    private(set) var frameIndex = 0
    private var completedLoops = 0
    private var playback: Task<Void, Never>?

    deinit { playback?.cancel() }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {
        super.draw(withFrame: cellFrame, in: controlView, characterIndex: characterIndex, layoutManager: layoutManager)
        guard playback == nil, let animation, let view = controlView as? MarkdownTextView,
              let image, nextFrame(in: animation) != nil,
              visibleAttachmentRect(in: view, at: characterIndex, cell: self) != nil else { return }
        let pixelScale = view.window?.backingScaleFactor ?? 1
        let edge = max(1, Int(ceil(min(4096, max(image.size.width, image.size.height) * pixelScale))))
        let size = image.size
        let alt = image.accessibilityDescription
        playback = Task { @MainActor [weak self, weak view] in
            defer { self?.playback = nil }
            let decoder = MarkdownAnimationDecoder(data: animation.data, frameCount: animation.frameCount, maxPixels: edge)
            while let current = self?.frameIndex, let next = self?.nextFrame(in: animation) {
                try? await Task.sleep(for: .seconds(animation.delay(for: current)))
                guard !Task.isCancelled, visibleAttachmentRect(in: view, at: characterIndex, cell: self) != nil,
                      let frame = await decoder.frame(at: next, maxPixels: edge),
                      let self, let view,
                      let rect = visibleAttachmentRect(in: view, at: characterIndex, cell: self) else { return }
                let displayed = NSImage(cgImage: frame, size: size)
                displayed.accessibilityDescription = alt
                self.image = displayed
                self.frameIndex = next
                if next == 0 { self.completedLoops += 1 }
                view.setNeedsDisplay(rect)
            }
        }
    }

    private func nextFrame(in animation: RasterImageAnimation) -> Int? {
        if frameIndex + 1 < animation.frameCount { return frameIndex + 1 }
        return animation.loopCount == 0 || completedLoops + 1 < animation.loopCount ? 0 : nil
    }
}
