import AppKit
import FoldGitCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct DiffFileContext: Hashable, Sendable {
    var old: GitFileVersion
    var new: GitFileVersion

    static let unstaged = Self(old: .index, new: .workingTree)
    static let staged = Self(old: .revision("HEAD"), new: .index)

    func version(for file: FileDiff, oldSide: Bool) -> GitFileVersion {
        if file.extendedHeaderLines.contains(where: { $0.hasPrefix(oldSide ? "new file mode " : "deleted file mode ") }) {
            return .absent
        }
        let version = oldSide ? old : new
        // Blob IDs also cover untracked files included in a stash's third parent.
        if case .revision = version,
           let line = file.extendedHeaderLines.first(where: { $0.hasPrefix("index ") }),
           let pair = line.split(separator: " ").dropFirst().first {
            let objects = pair.components(separatedBy: "..")
            if objects.count == 2 {
                let object = objects[oldSide ? 0 : 1]
                if !object.isEmpty, object.allSatisfy({ $0.isHexDigit }) {
                    return object.allSatisfy({ $0 == "0" }) ? .absent : .blob(object)
                }
            }
        }
        return version
    }
}

extension EnvironmentValues {
    @Entry var diffFileContext: DiffFileContext?
    @Entry var diffFileRefreshID = 0
}

/// CGImage is immutable and can safely cross the decoding task boundary.
struct DiffImage: @unchecked Sendable {
    let image: CGImage
    let pixelWidth: Int
    let pixelHeight: Int
    let byteCount: Int
    let format: String
    let svgData: Data?

    var isVector: Bool { svgData != nil }

    static let maxSVGBytes = FileContentReader.maximumBytes
    static let maxInitialSVGRasterDimension = 2_048
    static let maxSVGRasterDimension = 4_096
    static let maxSVGRasterPixels = 16_000_000

    private static let supportedTypes = Set(CGImageSourceCopyTypeIdentifiers() as! [String])

    static func supports(path: String) -> Bool {
        guard let type = UTType(filenameExtension: (path as NSString).pathExtension) else { return false }
        return supportedTypes.contains(type.identifier)
    }

    static func isSVG(path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == "svg"
    }

    static func supportsPreview(path: String) -> Bool {
        supports(path: path) || isSVG(path: path)
    }

    static func clampedSVGPixelSize(for size: CGSize, maxEdge: Int = maxSVGRasterDimension) -> (width: Int, height: Int) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return (1, 1)
        }
        let maxDimension = Double(max(1, maxEdge))
        let edgeScale = min(1.0, maxDimension / max(size.width, size.height))
        let pixelLimitScale = min(1.0, sqrt(Double(maxSVGRasterPixels) / (size.width * size.height)))
        let scale = min(edgeScale, pixelLimitScale)
        let width = max(1, Int((size.width * scale).rounded(.down)))
        let height = max(1, Int((size.height * scale).rounded(.down)))
        return (width, height)
    }

    private static func looksLikeSVG(_ data: Data) -> Bool {
        let text: String?
        if data.starts(with: [0xFF, 0xFE]) {
            text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        } else if data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        } else {
            let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
            text = String(data: bytes, encoding: .utf8)
        }
        return text?.range(of: "<svg", options: .caseInsensitive) != nil
    }

    static func decode(_ data: Data) throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            throw GitExecutionError(description: String(localized: "The image could not be decoded."))
        }
        guard Double(width) * Double(height) <= 40_000_000 else {
            throw GitExecutionError(description: String(localized: "The image is too large to preview."))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw GitExecutionError(description: String(localized: "The image could not be decoded."))
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int
        let swapsDimensions = orientation.map { (5...8).contains($0) } == true
        let type = UTType(identifier as String)
        return Self(image: image, pixelWidth: swapsDimensions ? height : width,
                    pixelHeight: swapsDimensions ? width : height, byteCount: data.count,
                    format: type?.preferredFilenameExtension?.uppercased() ?? (identifier as String),
                    svgData: nil)
    }

    static func decodeSVG(_ data: Data) throws -> Self {
        guard !data.isEmpty else {
            throw GitExecutionError(description: String(localized: "The SVG could not be rendered."))
        }
        guard data.count <= maxSVGBytes else {
            throw GitExecutionError(description: String(localized: "The image is too large to preview."))
        }
        guard looksLikeSVG(data),
              let nsImage = NSImage(data: data),
              !nsImage.representations.isEmpty,
              nsImage.size.width.isFinite, nsImage.size.height.isFinite,
              nsImage.size.width > 0, nsImage.size.height > 0 else {
            throw GitExecutionError(description: String(localized: "The SVG could not be rendered."))
        }
        let intrinsicWidth = max(1, Int(round(nsImage.size.width)))
        let intrinsicHeight = max(1, Int(round(nsImage.size.height)))
        let raster = clampedSVGPixelSize(
            for: CGSize(width: Double(intrinsicWidth) * 2, height: Double(intrinsicHeight) * 2),
            maxEdge: maxInitialSVGRasterDimension
        )
        let cgImage = try rasterizeSVG(nsImage, pixelWidth: raster.width, pixelHeight: raster.height)
        return Self(
            image: cgImage,
            pixelWidth: intrinsicWidth,
            pixelHeight: intrinsicHeight,
            byteCount: data.count,
            format: "SVG",
            svgData: data
        )
    }

    static func rasterizeSVG(_ data: Data, pixelWidth: Int, pixelHeight: Int) throws -> CGImage {
        guard looksLikeSVG(data), let nsImage = NSImage(data: data), !nsImage.representations.isEmpty else {
            throw GitExecutionError(description: String(localized: "The SVG could not be rendered."))
        }
        return try rasterizeSVG(nsImage, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    private static func rasterizeSVG(_ nsImage: NSImage, pixelWidth: Int, pixelHeight: Int) throws -> CGImage {
        let clamped = clampedSVGPixelSize(for: CGSize(width: pixelWidth, height: pixelHeight))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: clamped.width,
            pixelsHigh: clamped.height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw GitExecutionError(description: String(localized: "The SVG could not be rendered."))
        }
        rep.size = NSSize(width: clamped.width, height: clamped.height)
        guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
            throw GitExecutionError(description: String(localized: "The SVG could not be rendered."))
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphicsContext
        graphicsContext.imageInterpolation = .high
        nsImage.draw(
            in: NSRect(x: 0, y: 0, width: clamped.width, height: clamped.height),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        guard let cgImage = rep.cgImage else {
            throw GitExecutionError(description: String(localized: "The SVG could not be rendered."))
        }
        return cgImage
    }

    func rasterize(pixelSize: CGSize) -> CGImage? {
        guard let svgData else { return nil }
        let clamped = Self.clampedSVGPixelSize(for: pixelSize)
        return try? Self.rasterizeSVG(svgData, pixelWidth: clamped.width, pixelHeight: clamped.height)
    }
}

enum DiffImageState {
    case loading
    case absent
    case loaded(DiffImage)
    case failed(String)

    static func load(directory: URL, path: String, version: GitFileVersion) async -> Self {
        do {
            guard let data = try await GitFileContent.read(at: directory, path: path, version: version) else { return .absent }
            let isSVG = DiffImage.isSVG(path: path)
            let image = try await Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return isSVG ? try DiffImage.decodeSVG(data) : try DiffImage.decode(data)
            }.value
            try Task.checkCancellation()
            return .loaded(image)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

struct ImageDiffZoom {
    static func scale(pixelSize: CGSize, viewport: CGSize, displayScale: CGFloat, zoom: CGFloat?) -> CGFloat {
        if let zoom { return zoom / displayScale }
        return max(0.001, min(1 / displayScale,
                             min(max(1, viewport.width - 32) / pixelSize.width,
                                 max(1, viewport.height - 32) / pixelSize.height)))
    }
}
