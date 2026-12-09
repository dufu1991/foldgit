import FoldGitCore
import SwiftUI

enum ImagePreviewBackground: String, CaseIterable, Identifiable {
    case checkerboard, light, dark
    var id: Self { self }
}

struct ImageDiffView: View {
    private let oldPath: String
    private let newPath: String
    private let oldVersion: GitFileVersion
    private let newVersion: GitFileVersion
    private let contentID: String
    private let onShowSource: (() -> Void)?

    init(fileDiff: FileDiff, context: DiffFileContext, onShowSource: (() -> Void)? = nil) {
        oldPath = fileDiff.fromFilePath
        newPath = fileDiff.toFilePath
        oldVersion = context.version(for: fileDiff, oldSide: true)
        newVersion = context.version(for: fileDiff, oldSide: false)
        contentID = fileDiff.raw
        self.onShowSource = onShowSource
    }

    init(untrackedPath: String, onShowSource: (() -> Void)? = nil) {
        oldPath = untrackedPath
        newPath = untrackedPath
        oldVersion = .absent
        newVersion = .workingTree
        contentID = untrackedPath
        self.onShowSource = onShowSource
    }
    @Environment(\.folder) private var folder
    @Environment(\.diffFileRefreshID) private var refreshID
    @AppStorage(PreferenceKey.diffLayout.rawValue) private var layout = DiffLayout.automatic
    @AppStorage("imagePreviewBackground") private var previewBackground = ImagePreviewBackground.checkerboard
    @State private var viewportWidth: CGFloat = 0
    @State private var oldImage = DiffImageState.loading
    @State private var newImage = DiffImageState.loading
    @State private var zoom: CGFloat?
    @State private var oldFitZoom: CGFloat = 1
    @State private var newFitZoom: CGFloat = 1

    private var currentZoom: CGFloat { zoom ?? min(oldFitZoom, newFitZoom) }

    private var comparisonLayout: AnyLayout {
        if layout.resolved(for: viewportWidth) == .unified {
            return AnyLayout(VStackLayout(spacing: 0))
        }
        return AnyLayout(HStackLayout(alignment: .top, spacing: 0))
    }

    private struct Request: Hashable {
        let directory: URL?
        let contentID: String
        let refreshID: Int
        let oldVersion: GitFileVersion
        let newVersion: GitFileVersion
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            comparisonLayout {
                ImageDiffColumn(title: "Before", state: oldImage, zoom: currentZoom,
                                background: previewBackground, fitZoom: $oldFitZoom, onShowSource: onShowSource)
                Divider()
                ImageDiffColumn(title: "After", state: newImage, zoom: currentZoom,
                                background: previewBackground, fitZoom: $newFitZoom, onShowSource: onShowSource)
            }
        }
        .font(.system(.callout))
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
        .padding(.vertical, 8)
        .textSelection(.disabled)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .task(id: Request(directory: folder, contentID: contentID, refreshID: refreshID, oldVersion: oldVersion, newVersion: newVersion)) {
            oldImage = .loading
            newImage = .loading
            guard let folder else { return }
            async let old = DiffImageState.load(directory: folder, path: oldPath, version: oldVersion)
            async let new = DiffImageState.load(directory: folder, path: newPath, version: newVersion)
            let results = await (old, new)
            guard !Task.isCancelled else { return }
            oldImage = results.0
            newImage = results.1
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Label("Image Comparison", systemImage: "photo.on.rectangle")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                ImagePreviewBackgroundPicker(selection: $previewBackground)
                zoomControls
            }
            HStack(spacing: 8) {
                ImagePreviewBackgroundPicker(selection: $previewBackground)
                Spacer(minLength: 8)
                zoomControls
            }
            VStack(alignment: .trailing, spacing: 8) {
                ImagePreviewBackgroundPicker(selection: $previewBackground)
                zoomControls
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(10)
    }

    private var zoomControls: some View {
        ImagePreviewZoomControls(zoom: $zoom, fitZoom: min(oldFitZoom, newFitZoom))
    }
}

struct FileImagePreviewView: View {
    let image: DiffImage
    @AppStorage("imagePreviewBackground") private var previewBackground = ImagePreviewBackground.checkerboard
    @State private var zoom: CGFloat?
    @State private var fitZoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    ImagePreviewMetadata(image: image)
                    Spacer(minLength: 12)
                    ImagePreviewBackgroundPicker(selection: $previewBackground)
                    ImagePreviewZoomControls(zoom: $zoom, fitZoom: fitZoom)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ImagePreviewMetadata(image: image)
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        ImagePreviewBackgroundPicker(selection: $previewBackground)
                        ImagePreviewZoomControls(zoom: $zoom, fitZoom: fitZoom)
                    }
                }
            }
            .padding(10)
            Divider()
            ImagePreviewCanvas(title: "Preview", state: .loaded(image), zoom: zoom,
                               background: previewBackground, fitZoom: $fitZoom)
        }
        .font(.callout)
        .textSelection(.disabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct FileSVGPreviewView: View {
    let document: FileContentDocument
    var onShowSource: (() -> Void)? = nil
    @State private var state: DiffImageState = .loading

    var body: some View {
        VStack(spacing: 0) {
            switch state {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let image):
                FileImagePreviewView(image: image)
            case .absent:
                unavailableView(message: String(localized: "The SVG could not be rendered."))
            case .failed(let message):
                unavailableView(message: message)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: document.id) {
            state = .loading
            let result = await Self.decode(document)
            guard !Task.isCancelled else { return }
            state = result
        }
    }

    static func decode(_ document: FileContentDocument) async -> DiffImageState {
        let data = Data(document.text.utf8)
        return await Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                return DiffImageState.loaded(try DiffImage.decodeSVG(data))
            } catch is CancellationError {
                return DiffImageState.loading
            } catch {
                return DiffImageState.failed(error.localizedDescription)
            }
        }.value
    }

    private func unavailableView(message: String) -> some View {
        VStack(spacing: 10) {
            Label("SVG Preview Unavailable", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(verbatim: message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let onShowSource {
                Button("Source Code", action: onShowSource)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("svgFallbackSourceButton")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ImagePreviewBackgroundPicker: View {
    @Binding var selection: ImagePreviewBackground

    var body: some View {
        Picker("Preview Background", selection: $selection) {
            Label("Checkerboard", systemImage: "checkerboard.rectangle")
                .labelStyle(.iconOnly)
                .help("Checkerboard")
                .tag(ImagePreviewBackground.checkerboard)
            Label("Light", systemImage: "sun.max")
                .labelStyle(.iconOnly)
                .help("Light")
                .tag(ImagePreviewBackground.light)
            Label("Dark", systemImage: "moon")
                .labelStyle(.iconOnly)
                .help("Dark")
                .tag(ImagePreviewBackground.dark)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Preview Background")
    }
}

private struct ImagePreviewZoomControls: View {
    @Binding var zoom: CGFloat?
    let fitZoom: CGFloat
    private var currentZoom: CGFloat { zoom ?? fitZoom }

    var body: some View {
        HStack(spacing: 8) {
            Button("Fit") { zoom = nil }
                .help("Fit Images to the Preview Area")
                .accessibilityAddTraits(zoom == nil ? .isSelected : [])
            Button("Actual Size") { zoom = 1 }
                .help("Show One Image Pixel per Screen Pixel")
                .accessibilityAddTraits(zoom == 1 ? .isSelected : [])
            Button {
                zoom = max(0.125, currentZoom / 2)
            } label: {
                Label("Zoom Out", systemImage: "minus.magnifyingglass").labelStyle(.iconOnly)
            }
            .help("Zoom Out")
            .disabled(currentZoom <= 0.125)
            Text(zoom.map { Double($0).formatted(.percent.precision(.fractionLength(0))) } ?? String(localized: "Fit"))
                .monospacedDigit()
                .frame(minWidth: 42)
            Button {
                zoom = min(8, max(0.125, currentZoom * 2))
            } label: {
                Label("Zoom In", systemImage: "plus.magnifyingglass").labelStyle(.iconOnly)
            }
            .help("Zoom In")
            .disabled(zoom.map { $0 >= 8 } == true)
        }
        .fixedSize()
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

private struct ImageDiffColumn: View {
    let title: LocalizedStringKey
    let state: DiffImageState
    let zoom: CGFloat?
    let background: ImagePreviewBackground
    @Binding var fitZoom: CGFloat
    var onShowSource: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.medium)
                if case .loaded(let image) = state {
                    ImagePreviewMetadata(image: image)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: 80, alignment: .topLeading)
            Divider()
            ImagePreviewCanvas(title: title, state: state, zoom: zoom,
                               background: background, fitZoom: $fitZoom, onShowSource: onShowSource)
                .frame(height: 300)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }
}

private struct ImagePreviewMetadata: View {
    let image: DiffImage

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                dimensions
                Text(verbatim: "·")
                details
            }
            VStack(alignment: .leading, spacing: 2) {
                dimensions
                details
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }

    private var dimensions: some View {
        Text(verbatim: "\(image.pixelWidth) × \(image.pixelHeight) px")
    }

    private var details: some View {
        Text(verbatim: "\(ByteCountFormatter.string(fromByteCount: Int64(image.byteCount), countStyle: .file)) · \(image.format)")
    }
}

private struct ImagePreviewCanvas: View {
    let title: LocalizedStringKey
    let state: DiffImageState
    let zoom: CGFloat?
    let background: ImagePreviewBackground
    @Binding var fitZoom: CGFloat
    var onShowSource: (() -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    @State private var vectorRender: (key: VectorRenderKey, image: CGImage)?

    private struct VectorRenderKey: Hashable {
        let imageID: ObjectIdentifier
        let width: Int
        let height: Int
    }

    private var pixelSize: CGSize {
        if case .loaded(let image) = state {
            return CGSize(width: image.pixelWidth, height: image.pixelHeight)
        }
        return .zero
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                backdrop
                switch state {
                case .loaded(let image):
                    let scale = ImageDiffZoom.scale(
                        pixelSize: CGSize(width: image.pixelWidth, height: image.pixelHeight),
                        viewport: geometry.size, displayScale: displayScale, zoom: zoom)
                    let width = CGFloat(image.pixelWidth) * scale
                    let height = CGFloat(image.pixelHeight) * scale
                    let targetPixels = image.isVector
                        ? DiffImage.clampedSVGPixelSize(for: CGSize(width: ceil(width * displayScale), height: ceil(height * displayScale)))
                        : (image.image.width, image.image.height)
                    let renderKey = VectorRenderKey(imageID: ObjectIdentifier(image.image), width: targetPixels.0, height: targetPixels.1)
                    let displayedImage = (image.isVector && vectorRender?.key == renderKey ? vectorRender?.image : nil) ?? image.image
                    ScrollView([.horizontal, .vertical]) {
                        Image(decorative: displayedImage, scale: 1)
                            .resizable()
                            .interpolation(image.isVector || zoom.map { $0 > 1 } != true ? .high : .none)
                            .frame(width: width, height: height)
                            .padding(16)
                            .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                    }
                    .defaultScrollAnchor(.center)
                    .accessibilityLabel(title)
                    .task(id: renderKey) {
                        guard image.isVector,
                              targetPixels.0 > image.image.width || targetPixels.1 > image.image.height else {
                            return
                        }
                        let rasterized = await Task.detached(priority: .userInitiated) {
                            image.rasterize(pixelSize: CGSize(width: targetPixels.0, height: targetPixels.1))
                        }.value
                        guard !Task.isCancelled, let rasterized else { return }
                        vectorRender = (renderKey, rasterized)
                    }
                case .loading:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .absent:
                    placeholder("No Image in This Version", systemImage: "photo")
                case .failed(let message):
                    VStack(spacing: 8) {
                        Label("Image Preview Unavailable", systemImage: "exclamationmark.triangle")
                        Text(verbatim: message).font(.caption).textSelection(.enabled)
                        if let onShowSource {
                            Button("Source Code", action: onShowSource)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding()
                }
            }
            .clipped()
            .onChange(of: [geometry.size, pixelSize, CGSize(width: displayScale, height: displayScale)], initial: true) { _, _ in
                guard pixelSize.width > 0, pixelSize.height > 0 else { return }
                fitZoom = ImageDiffZoom.scale(pixelSize: pixelSize, viewport: geometry.size,
                                             displayScale: displayScale, zoom: nil) * displayScale
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private var backdrop: some View {
        switch background {
        case .checkerboard:
            ImageCheckerboard()
        case .light:
            Color.white
        case .dark:
            Color(white: 0.12)
        }
    }

    private func placeholder(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
    }
}

private struct ImageCheckerboard: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 12
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .textBackgroundColor)))
            var squares = Path()
            for row in 0..<Int(ceil(size.height / tile)) {
                for column in 0..<Int(ceil(size.width / tile)) where (row + column).isMultiple(of: 2) {
                    squares.addRect(CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
                }
            }
            context.fill(squares, with: .color(.secondary.opacity(0.1)))
        }
        .accessibilityHidden(true)
    }
}
