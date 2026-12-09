import Foundation
import Markdown

struct MarkdownImage: Sendable {
    let source: String
    let alt: String
    var lightSource: String?
    var darkSource: String?
    var width: String?

    func targets(dark: Bool) -> [String] {
        let preferred = dark ? darkSource : lightSource
        return [preferred == source ? nil : preferred, source].compactMap { $0 }.filter { !$0.isEmpty }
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
                                              width: img.attributes["width"])
                    if tag == "picture" {
                        for source in element.descendants(named: "source") {
                            guard let srcset = source.attributes["srcset"] else { continue }
                            let media = (source.attributes["media"] ?? "").lowercased().filter { !$0.isWhitespace }
                            guard let url = srcset.split(separator: ",").first?.split(whereSeparator: \.isWhitespace).first else { continue }
                            if image.lightSource == nil && (media.isEmpty || media == "(prefers-color-scheme:light)") { image.lightSource = String(url) }
                            if image.darkSource == nil && (media.isEmpty || media == "(prefers-color-scheme:dark)") { image.darkSource = String(url) }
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
