import Foundation
import Markdown

struct MarkdownImage: Sendable {
    struct Target: Hashable, Sendable {
        let url: String
        let density: CGFloat
    }

    let source: String
    let alt: String
    var width: String?
    var height: String?
    var sourceSet: MarkdownImageSourceSet?
    var lightSourceSet: MarkdownImageSourceSet?
    var darkSourceSet: MarkdownImageSourceSet?

    func resolvedTargets(dark: Bool, width availableWidth: CGFloat, scale: CGFloat) -> [Target] {
        let displayWidth = min(availableWidth, dimension(width, relativeTo: availableWidth) ?? availableWidth)
        let art = dark ? darkSourceSet : lightSourceSet
        var seen = Set<String>()
        let candidates: [(url: String, density: CGFloat)?] = [
            art?.target(width: displayWidth, scale: scale),
            sourceSet?.target(width: displayWidth, scale: scale, fallback: source),
            (source, 1),
        ]
        return candidates.compactMap { candidate -> Target? in
            guard let candidate, !candidate.url.isEmpty, seen.insert(candidate.url).inserted else { return nil }
            return Target(url: candidate.url, density: candidate.density)
        }
    }

    func targets(dark: Bool, width availableWidth: CGFloat, scale: CGFloat) -> [String] {
        resolvedTargets(dark: dark, width: availableWidth, scale: scale).map(\.url)
    }

    func displaySize(for intrinsic: CGSize, availableWidth: CGFloat, density: CGFloat = 1) -> CGSize {
        let safeDensity = density.isFinite && density > 0 ? density : 1
        let intrinsicWidth = max(1, intrinsic.width) / safeDensity
        let intrinsicHeight = max(1, intrinsic.height) / safeDensity
        let width = dimension(self.width, relativeTo: availableWidth)
        let height = dimension(self.height)
        let aspect = intrinsicWidth / intrinsicHeight
        let preferredWidth = width ?? height.map { $0 * aspect } ?? intrinsicWidth
        let preferredHeight = height ?? preferredWidth / aspect
        let safeAvailableWidth = max(1, availableWidth)
        let scale = min(1, safeAvailableWidth / preferredWidth, 16_384 / preferredHeight)
        return CGSize(width: max(1, preferredWidth * scale), height: max(1, preferredHeight * scale))
    }

    func placeholderSize(availableWidth: CGFloat, inline: Bool) -> CGSize {
        let maxWidth = max(1, availableWidth)
        let explicitWidth = dimension(width, relativeTo: maxWidth)
        let explicitHeight = dimension(height)
        if let explicitWidth, let explicitHeight {
            let scale = min(1, maxWidth / explicitWidth, 16_384 / explicitHeight)
            return CGSize(width: max(1, explicitWidth * scale), height: max(1, explicitHeight * scale))
        }
        if let explicitWidth {
            let width = min(maxWidth, explicitWidth)
            let height = inline ? min(width, 28) : (width <= 120 ? width : min(300, max(60, (width * 9 / 16).rounded())))
            return CGSize(width: max(1, width), height: max(1, height))
        }
        if let explicitHeight {
            let height = min(16_384, explicitHeight)
            let preferredWidth = height <= 36 ? max(height * 3, 72) : height * 16 / 9
            return CGSize(width: max(1, min(maxWidth, preferredWidth.rounded())), height: max(1, height))
        }
        if inline {
            let width = min(maxWidth, max(64, min(160, CGFloat(max(4, min(20, alt.count))) * 7 + 36)))
            return CGSize(width: max(1, width), height: 22)
        }
        let width = min(maxWidth, 480)
        let height = min(240, max(120, (width * 9 / 16).rounded()))
        return CGSize(width: max(1, width), height: max(1, height))
    }

    private func dimension(_ attribute: String?, relativeTo reference: CGFloat? = nil) -> CGFloat? {
        guard let attribute else { return nil }
        let value = attribute.trimmingCharacters(in: .whitespacesAndNewlines)
        let percent = value.hasSuffix("%")
        let number = percent ? value.dropLast() : value.lowercased().hasSuffix("px") ? value.dropLast(2) : value[...]
        guard let amount = Double(number), amount.isFinite, amount > 0 else { return nil }
        if percent, let reference { return max(1, min(16_384, reference * amount / 100)) }
        return percent ? nil : max(1, min(16_384, amount))
    }
}

struct MarkdownImageSourceSet: Sendable {
    private struct Candidate: Sendable {
        let url: String
        let resolution: CGFloat
        let usesWidth: Bool
    }

    private let candidates: [Candidate]

    init?(_ source: String?) {
        guard var remaining = source?[...] else { return nil }
        var candidates: [Candidate] = []
        while !remaining.isEmpty {
            remaining = remaining.drop(while: { $0.isWhitespace || $0 == "," })
            guard !remaining.isEmpty else { break }
            var url = remaining.prefix(while: { !$0.isWhitespace })
            remaining = remaining[url.endIndex...]
            if url.last == "," {
                while url.last == "," { url = url.dropLast() }
                candidates.append(Candidate(url: String(url), resolution: 1, usesWidth: false))
                continue
            }
            let descriptors = remaining.prefix(while: { $0 != "," })
            remaining = remaining[descriptors.endIndex...]
            let tokens = descriptors.split(whereSeparator: \.isWhitespace)
            guard tokens.count <= 1 else { continue }
            guard let token = tokens.first else {
                candidates.append(Candidate(url: String(url), resolution: 1, usesWidth: false))
                continue
            }
            let usesWidth = token.hasSuffix("w")
            guard usesWidth || token.hasSuffix("x"),
                  let value = Double(token.dropLast()), value.isFinite, value > 0,
                  !usesWidth || value.rounded(.down) == value else { continue }
            candidates.append(Candidate(url: String(url), resolution: value, usesWidth: usesWidth))
        }
        guard !candidates.isEmpty else { return nil }
        self.candidates = candidates
    }

    func target(width: CGFloat, scale: CGFloat, fallback: String? = nil) -> (url: String, density: CGFloat)? {
        let usesWidth = candidates.contains(where: \.usesWidth)
        var candidates = candidates.filter { $0.usesWidth == usesWidth }
        if !usesWidth, let fallback, !fallback.isEmpty, !candidates.contains(where: { $0.resolution == 1 }) {
            candidates.append(Candidate(url: fallback, resolution: 1, usesWidth: false))
        }
        let resolution = usesWidth ? width * scale : scale
        guard let selected = candidates.filter({ $0.resolution >= resolution }).min(by: { $0.resolution < $1.resolution })
                ?? candidates.max(by: { $0.resolution < $1.resolution }) else {
            return nil
        }
        return (selected.url, usesWidth ? 1 : selected.resolution)
    }
}

extension MarkdownDocument {
    // Parse sibling HTML tags together so that wrappers can also style native Markdown children.
    static func appendChildren(of parent: Markup, style: MarkdownStyle, to parts: inout [MarkdownPart]) throws {
        let children = parent.children
        guard children.contains(where: { $0 is InlineHTML || $0 is HTMLBlock }) else {
            for child in children { try append(child, style: style, to: &parts) }
            return
        }
        let marker = "foldgit-" + UUID().uuidString.lowercased()
        var fragment = ""
        var content = [Markup]()
        for child in children {
            if let html = child as? InlineHTML { fragment += html.rawHTML }
            else if let html = child as? HTMLBlock {
                fragment += html.rawHTML + "<\(marker)></\(marker)>"
            } else {
                fragment += "<\(marker) index='\(content.count)'></\(marker)>"
                content.append(child)
            }
        }
        let root = HTMLFragmentParser.parse(fragment)
        func visit(_ node: HTMLFragmentParser.Node, style: MarkdownStyle) throws {
            try Task.checkCancellation()
            switch node {
            case let .text(value):
                if !value.isEmpty { parts.append(.text(value, style)) }
            case let .element(element):
                var style = style
                let tag = element.tag
                if element.attributes["align"]?.lowercased() == "center" { style.centered = true }
                switch tag {
                case marker:
                    if let rawIndex = element.attributes["index"], let index = Int(rawIndex), content.indices.contains(index) {
                        try append(content[index], style: style, to: &parts)
                    } else if !parts.isEmpty {
                        if case let .text(text, _) = parts.last, text.hasSuffix("\n") { return }
                        parts.append(.text("\n\n", style))
                    }
                    return
                case "script", "style", "iframe", "template", "object", "head": return
                case "br": parts.append(.text("\n", style)); return
                case "a": style.link = element.attributes["href"]
                case "b", "strong": style.bold = true
                case "i", "em": style.italic = true
                case "code": style.code = true
                case "center": style.centered = true
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    let level = Int(tag.dropFirst()) ?? 1
                    style.heading = level
                    let title = element.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty { parts.append(.heading(level: level, title: title)) }
                case "picture", "img":
                    guard let img = tag == "img" ? element : element.firstDescendant(named: "img") else { return }
                    var image = MarkdownImage(source: img.attributes["src"] ?? "",
                                              alt: img.attributes["alt"] ?? "",
                                              width: img.attributes["width"],
                                              height: img.attributes["height"],
                                              sourceSet: MarkdownImageSourceSet(img.attributes["srcset"]))
                    if tag == "picture" {
                        for source in element.descendants(named: "source") {
                            guard let srcset = MarkdownImageSourceSet(source.attributes["srcset"]) else { continue }
                            let media = (source.attributes["media"] ?? "").lowercased().filter { !$0.isWhitespace }
                            if image.lightSourceSet == nil && (media.isEmpty || media == "(prefers-color-scheme:light)") { image.lightSourceSet = srcset }
                            if image.darkSourceSet == nil && (media.isEmpty || media == "(prefers-color-scheme:dark)") { image.darkSourceSet = srcset }
                        }
                    }
                    parts.append(.image(image, style)); return
                default: break
                }
                for child in element.children { try visit(child, style: style) }
                if ["p", "div", "center", "tr", "h1", "h2", "h3", "h4", "h5", "h6"].contains(tag) { parts.append(.text("\n", style)) }
            }
        }
        for child in root.children { try visit(child, style: style) }
    }
}

private enum HTMLFragmentParser {
    enum Node {
        case text(String)
        case element(Element)
    }

    final class Element {
        let tag: String
        let attributes: [String: String]
        var children: [Node] = []

        init(tag: String, attributes: [String: String] = [:]) {
            self.tag = tag
            self.attributes = attributes
        }

        var plainText: String {
            var output = ""
            for child in children {
                switch child {
                case .text(let value): output += value
                case .element(let element):
                    if element.tag == "br" { output += " " }
                    else if !["script", "style", "iframe", "template", "object", "head"].contains(element.tag) {
                        output += element.plainText
                    }
                }
            }
            return output
        }

        func firstDescendant(named name: String) -> Element? {
            for child in children {
                guard case let .element(element) = child else { continue }
                if element.tag == name { return element }
                if let match = element.firstDescendant(named: name) { return match }
            }
            return nil
        }

        func descendants(named name: String) -> [Element] {
            var matches: [Element] = []
            for child in children {
                guard case let .element(element) = child else { continue }
                if element.tag == name { matches.append(element) }
                matches.append(contentsOf: element.descendants(named: name))
            }
            return matches
        }
    }

    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    private static let rawTextTags: Set<String> = ["script", "style", "textarea", "title"]
    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "mdash": "—", "ndash": "–", "hellip": "…", "copy": "©", "reg": "®", "trade": "™",
        "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bull": "•", "middot": "·", "times": "×", "divide": "÷", "plusmn": "±", "deg": "°",
        "rarr": "→", "larr": "←", "uarr": "↑", "darr": "↓", "harr": "↔", "check": "✓", "cross": "✗",
    ]

    static func parse(_ html: String) -> Element {
        let root = Element(tag: "root")
        var stack = [root]
        var index = html.startIndex

        while index < html.endIndex {
            guard html[index] == "<" else {
                let nextTag = html[index...].firstIndex(of: "<") ?? html.endIndex
                appendText(String(html[index..<nextTag]), to: stack.last!)
                index = nextTag
                continue
            }
            let afterOpen = html.index(after: index)
            guard afterOpen < html.endIndex else {
                appendText("<", to: stack.last!)
                break
            }
            if html[afterOpen...].hasPrefix("!--") {
                let searchStart = html.index(afterOpen, offsetBy: 3)
                index = html[searchStart...].range(of: "-->")?.upperBound ?? html.endIndex
                continue
            }
            if html[afterOpen] == "!" || html[afterOpen] == "?" {
                index = html[afterOpen...].firstIndex(of: ">").map { html.index(after: $0) } ?? html.endIndex
                continue
            }
            if html[afterOpen] == "/" {
                var cursor = html.index(after: afterOpen)
                let nameStart = cursor
                while cursor < html.endIndex, isTagNameCharacter(html[cursor]) { cursor = html.index(after: cursor) }
                let closingTag = html[nameStart..<cursor].lowercased()
                index = html[cursor...].firstIndex(of: ">").map { html.index(after: $0) } ?? html.endIndex
                if !closingTag.isEmpty, let match = stack.lastIndex(where: { $0.tag == closingTag }), match > 0 {
                    stack.removeSubrange(match..<stack.endIndex)
                }
                continue
            }
            guard html[afterOpen].isASCII && html[afterOpen].isLetter else {
                appendText("<", to: stack.last!)
                index = afterOpen
                continue
            }

            var cursor = afterOpen
            while cursor < html.endIndex, isTagNameCharacter(html[cursor]) { cursor = html.index(after: cursor) }
            let tag = html[afterOpen..<cursor].lowercased()
            let (attributes, selfClosing, tagEnd) = parseAttributes(in: html, from: cursor)
            index = tagEnd

            if rawTextTags.contains(tag) {
                if !selfClosing, let closeRange = html[index...].range(of: "</\(tag)>", options: .caseInsensitive) {
                    index = closeRange.upperBound
                }
                stack.last!.children.append(.element(Element(tag: tag, attributes: attributes)))
                continue
            }

            let element = Element(tag: tag, attributes: attributes)
            stack.last!.children.append(.element(element))
            if !selfClosing && !voidTags.contains(tag) {
                stack.append(element)
            }
        }
        return root
    }

    private static func appendText(_ raw: String, to parent: Element) {
        let containsNewline = raw.contains("\n") || raw.contains("\r")
        let normalized = collapseWhitespace(decodeEntities(raw))
        guard !normalized.isEmpty else { return }
        if containsNewline && normalized == " " { return }
        parent.children.append(.text(normalized))
    }

    private static func parseAttributes(in html: String, from start: String.Index) -> ([String: String], Bool, String.Index) {
        var attributes: [String: String] = [:]
        var cursor = start
        var selfClosing = false

        while cursor < html.endIndex {
            while cursor < html.endIndex, html[cursor].isWhitespace { cursor = html.index(after: cursor) }
            guard cursor < html.endIndex else { break }
            if html[cursor] == ">" { return (attributes, selfClosing, html.index(after: cursor)) }
            if html[cursor] == "/" {
                selfClosing = true
                cursor = html.index(after: cursor)
                continue
            }
            selfClosing = false
            let nameStart = cursor
            while cursor < html.endIndex, !html[cursor].isWhitespace, html[cursor] != "=", html[cursor] != ">", html[cursor] != "/" {
                cursor = html.index(after: cursor)
            }
            let name = html[nameStart..<cursor].lowercased()
            while cursor < html.endIndex, html[cursor].isWhitespace { cursor = html.index(after: cursor) }
            var value = ""
            if cursor < html.endIndex, html[cursor] == "=" {
                cursor = html.index(after: cursor)
                while cursor < html.endIndex, html[cursor].isWhitespace { cursor = html.index(after: cursor) }
                if cursor < html.endIndex, html[cursor] == "\"" || html[cursor] == "'" {
                    let quote = html[cursor]
                    cursor = html.index(after: cursor)
                    let valueStart = cursor
                    while cursor < html.endIndex, html[cursor] != quote { cursor = html.index(after: cursor) }
                    value = decodeEntities(String(html[valueStart..<cursor]))
                    if cursor < html.endIndex { cursor = html.index(after: cursor) }
                } else {
                    let valueStart = cursor
                    while cursor < html.endIndex, !html[cursor].isWhitespace, html[cursor] != ">" {
                        cursor = html.index(after: cursor)
                    }
                    value = decodeEntities(String(html[valueStart..<cursor]))
                }
            }
            if !name.isEmpty, attributes[name] == nil {
                attributes[name] = value
            }
        }
        return (attributes, selfClosing, cursor)
    }

    private static func isTagNameCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_" || character == ":")
    }

    private static func collapseWhitespace(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var lastWasWhitespace = false
        for character in text {
            if character == " " || character == "\t" || character == "\n" || character == "\r" || character == "\u{0C}" {
                if !lastWasWhitespace {
                    result.append(" ")
                    lastWasWhitespace = true
                }
            } else {
                result.append(character)
                lastWasWhitespace = false
            }
        }
        return result
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        var cursor = text.startIndex
        while cursor < text.endIndex {
            guard text[cursor] == "&", let semi = text[cursor...].firstIndex(of: ";") else {
                result.append(text[cursor])
                cursor = text.index(after: cursor)
                continue
            }
            let body = text[text.index(after: cursor)..<semi]
            if !body.isEmpty, body.count <= 12, let decoded = decodeEntity(body) {
                result.append(decoded)
                cursor = text.index(after: semi)
            } else {
                result.append(text[cursor])
                cursor = text.index(after: cursor)
            }
        }
        return result
    }

    private static func decodeEntity(_ entity: Substring) -> String? {
        if entity.hasPrefix("#") {
            let digits = entity.dropFirst()
            let scalarValue: UInt32? = if digits.hasPrefix("x") || digits.hasPrefix("X") {
                UInt32(digits.dropFirst(), radix: 16)
            } else {
                UInt32(digits, radix: 10)
            }
            return scalarValue.flatMap(Unicode.Scalar.init).map(String.init)
        }
        return namedEntities[entity.lowercased()]
    }
}
