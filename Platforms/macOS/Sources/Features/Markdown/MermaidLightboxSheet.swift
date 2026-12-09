import AppKit
import NornaKit
import SwiftUI

struct MermaidLightboxSheet: View {
    let inspection: MermaidDiagramInspection
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1.0
    @State private var exportError: Error?

    private var renderedImage: NSImage? {
        guard let data = try? DiagramExporter.data(
            for: inspection.diagram.scene,
            theme: inspection.dark ? .appleDark : .appleLight,
            colorStyle: .themed,
            options: .init(format: .pdf, background: .transparent)
        ) else { return nil }
        return NSImage(data: data)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Button {
                        zoom = max(0.5, zoom - 0.25)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .disabled(zoom <= 0.5)
                    .help("Zoom Out")

                    Text(verbatim: "\(Int((zoom * 100).rounded()))%")
                        .font(.callout)
                        .monospacedDigit()
                        .frame(minWidth: 44)

                    Button {
                        zoom = min(4.0, zoom + 0.25)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .disabled(zoom >= 4.0)
                    .help("Zoom In")

                    Button("Reset Zoom") {
                        zoom = 1.0
                    }
                    .disabled(abs(zoom - 1.0) < 0.01)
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

            GeometryReader { geometry in
                ScrollView([.vertical, .horizontal]) {
                    if let image = renderedImage {
                        let baseScale = min(
                            max(0.25, (geometry.size.width - 48) / max(1, image.size.width)),
                            max(0.25, (geometry.size.height - 48) / max(1, image.size.height))
                        )
                        let fittedWidth = image.size.width * min(1.5, baseScale) * zoom
                        let fittedHeight = image.size.height * min(1.5, baseScale) * zoom
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: max(60, fittedWidth), height: max(60, fittedHeight))
                            .padding(24)
                            .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                    } else {
                        ContentUnavailableView("Diagram preview unavailable", systemImage: "exclamationmark.triangle")
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 680, idealWidth: 920, minHeight: 460, idealHeight: 680)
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
