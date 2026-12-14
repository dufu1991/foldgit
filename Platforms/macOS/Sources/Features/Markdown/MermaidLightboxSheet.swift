import AppKit
import NornaKit
import SwiftUI

struct MermaidLightboxSheet: View {
    let inspection: MermaidDiagramInspection
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1.0
    @State private var exportError: Error?

    private let renderedImage: NSImage?

    init(inspection: MermaidDiagramInspection) {
        self.inspection = inspection
        let data = try? DiagramExporter.data(
            for: inspection.diagram.scene,
            theme: inspection.dark ? .appleDark : .appleLight,
            colorStyle: .themed,
            options: .init(format: .pdf, background: .transparent)
        )
        renderedImage = data.flatMap(NSImage.init(data:))
    }

    var body: some View {
        let limits = MermaidScrollView.zoomRange
        let screenSize = NSScreen.main?.visibleFrame.size
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Button {
                        zoom = max(limits.lowerBound, zoom - 0.25)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .disabled(zoom <= limits.lowerBound)
                    .help("Zoom Out")

                    Text(verbatim: "\(Int((zoom * 100).rounded()))%")
                        .font(.callout)
                        .monospacedDigit()
                        .frame(minWidth: 44)

                    Button {
                        zoom = min(limits.upperBound, zoom + 0.25)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .disabled(zoom >= limits.upperBound)
                    .help("Zoom In")

                    Button("Reset Zoom") {
                        zoom = 1.0
                    }
                    .disabled(zoom == 1)
                }
                .controlSize(.small)

                Spacer()

                Button("Copy Source") {
                    SourceReferenceFormatter.copyToPasteboard(inspection.source)
                }
                Button("Export PNG") {
                    export(.png)
                }
                Button("Export SVG") {
                    export(.svg)
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
            .background(.bar)

            Divider()

            Group {
                if let image = renderedImage {
                    MermaidCanvas(image: image, zoom: $zoom)
                } else {
                    ContentUnavailableView("Diagram preview unavailable", systemImage: "exclamationmark.triangle")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(
            minWidth: 680,
            idealWidth: screenSize.map { min(1280, max(680, $0.width * 0.9)) } ?? 1280,
            maxWidth: .infinity,
            minHeight: 460,
            idealHeight: screenSize.map { min(900, max(460, $0.height * 0.9)) } ?? 900,
            maxHeight: .infinity
        )
        .presentationSizing(.fitted)
        .errorSheet($exportError, operation: "Export Diagram")
    }

    private func export(_ format: DiagramExportFormat) {
        do {
            try MermaidExportHelper.save(inspection.diagram, dark: inspection.dark, format: format)
        } catch {
            exportError = error
        }
    }
}

private struct MermaidCanvas: NSViewRepresentable {
    let image: NSImage
    @Binding var zoom: CGFloat

    func makeNSView(context: Context) -> MermaidScrollView {
        MermaidScrollView(image: image)
    }

    func updateNSView(_ scroll: MermaidScrollView, context: Context) {
        if scroll.zoom != zoom {
            scroll.onZoom = nil
            scroll.magnification = zoom
        }
        scroll.onZoom = { zoom = $0 }
    }
}

private final class MermaidClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard let frame = documentView?.frame else { return bounds }
        if frame.width < bounds.width { bounds.origin.x = frame.midX - bounds.width / 2 }
        if frame.height < bounds.height { bounds.origin.y = frame.midY - bounds.height / 2 }
        return bounds
    }
}

final class MermaidScrollView: NSScrollView {
    static let zoomRange: ClosedRange<CGFloat> = 0.5...4
    private let imageView = NSImageView()
    private(set) var zoom: CGFloat = 1
    var onZoom: ((CGFloat) -> Void)?

    init(image: NSImage) {
        super.init(frame: .zero)
        contentView = MermaidClipView()
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        usesPredominantAxisScrolling = false
        allowsMagnification = true
        minMagnification = Self.zoomRange.lowerBound
        maxMagnification = Self.zoomRange.upperBound
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        let canvas = NSView()
        canvas.addSubview(imageView)
        documentView = canvas
    }

    required init?(coder: NSCoder) { nil }

    override func tile() {
        super.tile()
        guard let canvas = documentView, let size = imageView.image?.size else { return }
        // Legacy scroll bars shrink the clip view as zoom increases. Keep the base fit stable.
        let viewport = bounds.size
        let fit = min((viewport.width - 48) / max(1, size.width), (viewport.height - 48) / max(1, size.height))
        let scale = min(1.5, max(0.25, fit))
        let imageSize = NSSize(width: max(60, size.width * scale), height: max(60, size.height * scale))
        guard imageSize != imageView.frame.size else { return }
        imageView.frame = NSRect(origin: NSPoint(x: 24, y: 24), size: imageSize)
        canvas.setFrameSize(NSSize(width: imageSize.width + 48, height: imageSize.height + 48))
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        // AppKit can temporarily overshoot the limits during a pinch.
        let scale = min(maxMagnification, max(minMagnification, magnification))
        guard scale != zoom else { return }
        zoom = scale
        onZoom?(scale)
    }

    #if DEBUG
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil, ProcessInfo.processInfo.arguments.contains("--trace-mermaid-wheel") else { return }
        FileHandle.standardError.write(Data("mermaid ready zoom=\(zoom)\n".utf8))
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .otherMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window || event.window === window.sheetParent || event.window == nil else { return event }
            let inside = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            if event.type != .scrollWheel {
                let detail = event.type == .magnify ? "pinch=\(event.magnification)" : "button=\(event.buttonNumber)"
                FileHandle.standardError.write(Data("mermaid \(detail) inside=\(inside) zoom=\(self.zoom)\n".utf8))
                return event
            }
            self.trace(event, level: "window same=\(event.window === window) inside=\(inside)")
            return event
        }
    }

    private func trace(_ event: NSEvent, level: String) {
        guard monitor != nil else { return }
        let raw = event.cgEvent
        let line = raw?.getIntegerValueField(.scrollWheelEventDeltaAxis1) ?? 0
        let pixel = raw?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) ?? 0
        let fixed = raw?.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) ?? 0
        let source = raw?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
        let tagged = raw?.getIntegerValueField(.eventSourceUserData) != 0
        let details = "wheel \(level) t=\(event.timestamp) dy=\(event.deltaY) y=\(event.scrollingDeltaY) x=\(event.scrollingDeltaX) line=\(line) px=\(pixel) fixed=\(fixed) phase=\(event.phase.rawValue) momentum=\(event.momentumPhase.rawValue) precise=\(event.hasPreciseScrollingDeltas) pid=\(source) tagged=\(tagged) inverted=\(event.isDirectionInvertedFromDevice) zoom=\(zoom)\n"
        FileHandle.standardError.write(Data(details.utf8))
    }
    #endif

    override func scrollWheel(with event: NSEvent) {
        #if DEBUG
        trace(event, level: "canvas")
        defer { trace(event, level: "result") }
        #endif
        // Some mouse drivers emit tagged, phased pixel deltas with a system source PID.
        let phased = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        var smoothedWheel = false
        if phased && event.hasPreciseScrollingDeltas {
            let raw = event.cgEvent
            let source = raw?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
            let tag = raw?.getIntegerValueField(.eventSourceUserData) ?? 0
            if source == 0 && tag == 0 {
                super.scrollWheel(with: event)
                return
            }
            smoothedWheel = source == 0 && tag != 0
        }
        // A high-resolution wheel can report a fractional line before it travels a whole pixel.
        let usePixels = event.hasPreciseScrollingDeltas && (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0)
        let x = usePixels ? event.scrollingDeltaX : event.deltaX
        let y = usePixels ? event.scrollingDeltaY : event.deltaY
        guard abs(y) > abs(x) else {
            super.scrollWheel(with: event)
            return
        }
        // Smoothed wheel ticks span many frames. Stop zooming on release.
        if smoothedWheel && !event.momentumPhase.isEmpty { return }
        let unitsPerStep: CGFloat = smoothedWheel ? 100 : (usePixels ? 10 : 1)
        let steps = (event.isDirectionInvertedFromDevice ? -y : y) / unitsPerStep
        let scale = zoom * pow(1.1, min(3, max(-3, steps)))
        let anchor = contentView.convert(event.locationInWindow, from: nil)
        setMagnification(min(maxMagnification, max(minMagnification, scale)), centeredAt: anchor)
    }
}
