import Foundation

extension MergeReader {
    /// An Astro page or component: the code between the `---` lines by line, and the elements after
    /// it one by one.
    static func astro(_ text: String) -> MergeNode? {
        let (front, body) = split(text)
        guard let page = markup(body) else { return nil }
        guard let front else { return page }
        let codeText = front.text
        let code = MergeNode(open: front.open, children: codeText.map { lines($0) } ?? [], close: front.close, rule: .lines, key: frontMatterKey)
        return joined(code, with: page)
    }

    /// The name of the part between the two `---` lines. It isn't in ``SharedTextMerge/Question/place``.
    static let frontMatterKey = "---"

    /// Puts the front part before the parts of `page`, in one tree.
    static func joined(_ front: MergeNode, with page: MergeNode) -> MergeNode {
        guard case .group(let open, let children, let close, let rule) = page.content else { return page }
        var front = front
        if children.isEmpty { return MergeNode(open: "", children: [front], close: open + close, rule: rule) }
        front.gap = open
        return MergeNode(open: "", children: [front] + children, close: close, rule: rule)
    }

    /// The part between the `---` lines at the start of `text`, and the text after them. `text` is
    /// `nil` for an empty part.
    static func split(_ text: String) -> (front: (open: String, text: String?, close: String)?, body: Substring) {
        let fence = #/(?:\u{FEFF}|[\s\u{FEFF}]*\n)?---[ \t]*\n/#.matchingSemantics(.unicodeScalar)
        guard let start = text.prefixMatch(of: fence) else { return (nil, text[...]) }
        let rest = text[start.range.upperBound...]
        if rest.hasPrefix("---") {
            return ((String(text[..<rest.startIndex]), nil, "---"), rest.dropFirst(3))
        }
        guard let end = rest.range(of: "\n---") else { return (nil, text[...]) }
        return ((String(text[..<rest.startIndex]), String(rest[..<end.lowerBound]), "\n---"), rest[end.upperBound...])
    }

    /// HTML, SVG or the body of an Astro file.
    static func markup(_ text: some StringProtocol) -> MergeNode? {
        var cursor = Cursor(text)
        let open = cursor.takeSpace()
        guard let (children, tail) = elements(&cursor, depth: 0), cursor.isAtEnd else { return nil }
        return MergeNode(open: open, children: children, close: tail, rule: .markup)
    }

    // MARK: Elements

    /// Elements whose content is one text for a writer, whatever is in it.
    private static let textElements: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "dt", "summary", "figcaption", "caption", "legend", "label", "button", "option",
        "pre", "address",
    ]
    /// Elements that are a part of the text around them.
    private static let inlineElements: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "br", "cite", "code", "data", "del", "dfn", "em", "i", "ins", "kbd", "mark", "q", "rb", "rp",
        "rt", "ruby", "s", "samp", "small", "span", "strong", "sub", "sup", "time", "tspan", "u", "var", "wbr",
    ]
    /// Elements whose content isn't markup.
    private static let rawElements: Set<String> = ["script", "style", "textarea", "title"]
    private static let emptyElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]

    private struct Element {
        var node: MergeNode
        /// Whether the element can be a part of a sentence.
        var isInline: Bool
    }

    /// The parts up to the next end tag, or to the end of the text.
    private static func elements(_ cursor: inout Cursor, depth: Int) -> (parts: [MergeNode], tail: String)? {
        guard depth < maximumDepth else { return nil }
        var parts: [MergeNode] = []
        /// Where the sentence that is being read started, and where its last character is.
        var sentence: (start: Int, end: Int)?
        func endSentence() {
            guard let (start, end) = sentence else { return }
            parts.append(MergeNode(cursor.text(from: start, to: end), gap: cursor.text(from: end)))
            sentence = nil
        }
        while !cursor.isAtEnd, !cursor.starts(with: "</") {
            let start = cursor.index
            var block: MergeNode?
            if cursor.starts(with: "<!--") {
                guard cursor.skip(past: "-->") else { return nil }
                block = MergeNode(cursor.text(from: start))
            } else if cursor.starts(with: "<!") || cursor.starts(with: "<?") {
                guard cursor.skip(past: ">") else { return nil }
                block = MergeNode(cursor.text(from: start))
            } else if cursor.current == UInt8(ascii: "{") {
                guard skipBraces(&cursor) else { return nil }
                // Code that makes elements is a part of its own. A value is a part of the text.
                let code = cursor.text(from: start)
                if code.contains(#/<[A-Za-z>]/#) { block = MergeNode(code) }
            } else if cursor.current == UInt8(ascii: "<"), let next = cursor.byte(at: 1), isNameStart(next) {
                guard let element = element(&cursor, depth: depth) else { return nil }
                if !element.isInline { block = element.node }
            } else {
                cursor.index += 1
            }

            if var block {
                let end = cursor.index
                cursor.index = start
                endSentence()
                cursor.index = end
                block.gap = cursor.takeSpace()
                parts.append(block)
            } else {
                sentence = (sentence?.start ?? start, cursor.index)
                _ = cursor.takeSpace()
            }
        }
        endSentence()
        guard !parts.isEmpty else { return ([], "") }
        let tail = parts[parts.count - 1].gap
        parts[parts.count - 1].gap = ""
        return (parts, tail)
    }

    private static func element(_ cursor: inout Cursor, depth: Int) -> Element? {
        let start = cursor.index
        cursor.index += 1
        // Empty for `<>`, which holds elements without a name of its own.
        let nameStart = cursor.index
        while let byte = cursor.current, !Cursor.isSpace(byte), !"/>{".utf8.contains(byte) { cursor.index += 1 }
        let name = cursor.text(from: nameStart)
        guard let isClosed = skipAttributes(&cursor) else { return nil }
        let isInline = inlineElements.contains(name)
        if isClosed || emptyElements.contains(name) {
            return Element(node: MergeNode(cursor.text(from: start)), isInline: isInline)
        }

        if rawElements.contains(name) {
            let contentStart = cursor.index
            while !cursor.isAtEnd, !isEndTag(cursor, of: name) { cursor.index += 1 }
            let contentEnd = cursor.index
            guard skipEndTag(&cursor, of: name) else { return nil }
            let open = cursor.text(from: start, to: contentStart), close = cursor.text(from: contentEnd)
            let content = cursor.text(from: contentStart, to: contentEnd)
            if name == "style", let sheet = styleSheet(content), case .group(let space, let children, let tail, let rule) = sheet.content {
                return Element(node: MergeNode(open: open + space, children: children, close: tail + close, rule: rule), isInline: false)
            }
            if name == "script", content.contains("\n") {
                return Element(node: MergeNode(open: open, children: lines(content), close: close, rule: .lines), isInline: false)
            }
            return Element(node: MergeNode(cursor.text(from: start)), isInline: false)
        }

        _ = cursor.takeSpace()
        let open = cursor.text(from: start)
        guard let (children, tail) = elements(&cursor, depth: depth + 1) else { return nil }
        let closeStart = cursor.index
        guard skipEndTag(&cursor, of: name) else { return nil }
        let close = tail + cursor.text(from: closeStart)
        // One sentence and nothing else is the element's own text, so the element is one part.
        let holdsOneText = children.count <= 1 && children.allSatisfy { node in
            if case .group = node.content { false } else { !node.text.hasPrefix("<") || isInline }
        }
        if isInline, holdsOneText { return Element(node: MergeNode(cursor.text(from: start)), isInline: true) }
        if holdsOneText && !children.isEmpty || textElements.contains(name) {
            return Element(node: MergeNode(cursor.text(from: start)), isInline: false)
        }
        return Element(node: MergeNode(open: open, children: children, close: close, rule: .markup), isInline: false)
    }

    /// Whether a `<` with `byte` after it starts a tag.
    private static func isNameStart(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20) || byte == UInt8(ascii: ">")
    }

    private static func isEndTag(_ cursor: Cursor, of name: String) -> Bool {
        guard cursor.starts(with: "</") else { return false }
        let count = name.utf8.count
        guard cursor.index + 2 + count <= cursor.end,
              cursor.bytes[(cursor.index + 2)..<(cursor.index + 2 + count)].elementsEqual(name.utf8) else { return false }
        return cursor.byte(at: 2 + count).map { Cursor.isSpace($0) || $0 == UInt8(ascii: ">") } ?? false
    }

    private static func skipEndTag(_ cursor: inout Cursor, of name: String) -> Bool {
        isEndTag(cursor, of: name) && cursor.skip(past: ">")
    }

    /// Goes past the rest of a start tag. Returns whether it ends with `/>`; `nil` when it doesn't end.
    private static func skipAttributes(_ cursor: inout Cursor) -> Bool? {
        while let byte = cursor.current {
            switch byte {
            case UInt8(ascii: ">"):
                cursor.index += 1
                return cursor.bytes[cursor.index - 2] == UInt8(ascii: "/")
            case UInt8(ascii: "{"):
                guard skipBraces(&cursor) else { return nil }
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                // HTML has no `\` in an attribute.
                let quote = byte
                cursor.index += 1
                while cursor.current != quote {
                    guard !cursor.isAtEnd else { return nil }
                    cursor.index += 1
                }
                cursor.index += 1
            case UInt8(ascii: "`"):
                guard cursor.skipQuoted() else { return nil }
            default:
                cursor.index += 1
            }
        }
        return nil
    }

    /// Goes past a `{…}`, with the code and the markup in it.
    private static func skipBraces(_ cursor: inout Cursor) -> Bool {
        var depth = 0
        while let byte = cursor.current {
            switch byte {
            case UInt8(ascii: "{"):
                depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 {
                    cursor.index += 1
                    return true
                }
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                // Markup in the code can have an apostrophe that no other one ends.
                if cursor.skipQuoted(oneLine: true) { continue }
            case UInt8(ascii: "`"):
                if cursor.skipQuoted() { continue }
            case UInt8(ascii: "/") where cursor.byte(at: 1) == UInt8(ascii: "*"):
                guard cursor.skip(past: "*/") else { return false }
                continue
            default:
                break
            }
            cursor.index += 1
        }
        return false
    }
}
