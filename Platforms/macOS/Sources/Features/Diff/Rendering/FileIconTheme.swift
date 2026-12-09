import AppKit

/// File icons use their own associations, independently of syntax highlighting.
struct FileIconTheme: Decodable, Sendable {
    let defaultIcon: String
    /// Icons with a separate drawing for light appearances, stored as `<icon>.light.svg`.
    let lightIcons: Set<String>
    let fileNames: [String: String]
    let fileExtensions: [String: String]

    static let bundled: FileIconTheme = {
        guard let url = Bundle.main.url(forResource: "MaterialFileIcons", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let theme = try? JSONDecoder().decode(FileIconTheme.self, from: data) else {
            preconditionFailure("The bundled Material Icon Theme associations are missing or invalid.")
        }
        return theme
    }()

    private static let iconNameLock = NSLock()
    private static let maxCachedIconNames = 4_096
    nonisolated(unsafe) private static var cachedIconNames: [String: String] = [:]

    func iconName(filePath: String) -> String {
        Self.iconNameLock.lock()
        if let cached = Self.cachedIconNames[filePath] {
            Self.iconNameLock.unlock()
            return cached
        }
        Self.iconNameLock.unlock()

        let resolved = resolveIconName(filePath: filePath)
        Self.iconNameLock.lock()
        if Self.cachedIconNames.count >= Self.maxCachedIconNames {
            Self.cachedIconNames.removeAll(keepingCapacity: true)
        }
        Self.cachedIconNames[filePath] = resolved
        Self.iconNameLock.unlock()
        return resolved
    }

    private func resolveIconName(filePath: String) -> String {
        let components = filePath.split(separator: "/").map { $0.lowercased() }

        // Some upstream rules include parent directories, such as .github/FUNDING.yml.
        // Try the longest path first, without matching partial directory names.
        for index in components.indices {
            let candidate = components[index...].joined(separator: "/")
            if let icon = fileNames[candidate] {
                return icon
            }
        }

        guard let filename = components.last else { return defaultIcon }
        // Removing one component at a time preserves compound suffix priority.
        // Also allow a leading dot, for example .env.production.
        for dot in filename.indices where filename[dot] == "." {
            let suffix = String(filename[filename.index(after: dot)...])
            if let icon = fileExtensions[suffix] {
                return icon
            }
        }
        return defaultIcon
    }

    /// SVG files are drawn by AppKit on demand; an asset catalog would also store two raster copies of each.
    @MainActor
    func image(filePath: String, isDark: Bool) -> NSImage {
        let icon = iconName(filePath: filePath)
        let file = !isDark && lightIcons.contains(icon) ? icon + ".light" : icon
        return Self.image(file: file) ?? Self.image(file: defaultIcon) ?? NSImage()
    }

    @MainActor private static var images: [String: NSImage] = [:]

    @MainActor
    private static let packedIcons: (data: Data, ranges: [String: Range<Int>])? = {
        guard let url = Bundle.main.url(forResource: "MaterialFileIcons", withExtension: "pack"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= 12,
              data.prefix(4) == Data("FGIC".utf8) else { return nil }
        func uint16(at offset: Int) -> Int {
            Int(data[offset]) | (Int(data[offset + 1]) << 8)
        }
        func uint32(at offset: Int) -> Int {
            Int(data[offset])
                | (Int(data[offset + 1]) << 8)
                | (Int(data[offset + 2]) << 16)
                | (Int(data[offset + 3]) << 24)
        }
        guard uint32(at: 4) == 1 else { return nil }
        let count = uint32(at: 8)
        var offset = 12
        var ranges: [String: Range<Int>] = [:]
        ranges.reserveCapacity(count)
        for _ in 0..<count {
            guard offset + 2 <= data.count else { return nil }
            let nameLen = uint16(at: offset)
            offset += 2
            guard offset + nameLen + 4 <= data.count,
                  let name = String(data: data[offset..<(offset + nameLen)], encoding: .utf8) else { return nil }
            offset += nameLen
            let dataLen = uint32(at: offset)
            offset += 4
            guard offset + dataLen <= data.count else { return nil }
            ranges[name] = offset..<(offset + dataLen)
            offset += dataLen
        }
        return (data, ranges)
    }()

    @MainActor
    static func image(file: String) -> NSImage? {
        if let image = images[file] { return image }
        if let packed = packedIcons, let range = packed.ranges[file],
           let image = NSImage(data: packed.data[range]) {
            images[file] = image
            return image
        }
        guard let url = Bundle.main.url(forResource: file, withExtension: "svg", subdirectory: "MaterialFileIcons"),
              let image = NSImage(contentsOf: url) else { return nil }
        images[file] = image
        return image
    }
}
