import Foundation

/// Collects the pieces of a ``PageText``: markup as it comes, and runs of text with the markup inside
/// them, which become passages.
struct PageTextBuilder {
    /// One thing in a run of text.
    enum Item {
        /// `raw` is the text as the file has it, for a run that has nothing to translate.
        case text(raw: String, words: String)
        /// Markup that goes around text. The end with the same name closes it.
        case open(name: String, [PageText.Piece])
        case close(name: String, String)
        /// Markup that stays as it is.
        case whole([PageText.Piece], label: String)
    }

    private indirect enum Node {
        case text(raw: String, words: String)
        case span([PageText.Piece], [Node], close: String)
        case whole([PageText.Piece], label: String)

        var hasText: Bool {
            switch self {
            case .text(_, let words): words.contains { !$0.isASCIISpace }
            case .span(_, let nodes, _): nodes.contains(where: \.hasText)
            case .whole: false
            }
        }

        var pieces: [PageText.Piece] {
            switch self {
            case .text(let raw, _): [.shown(raw)]
            case .span(let open, let nodes, let close): open + nodes.flatMap(\.pieces) + [.markup(close)]
            case .whole(let pieces, _): pieces
            }
        }

        /// The words outside the markup that stays, which is all that a translator can change.
        var words: String {
            switch self {
            case .text(_, let words): words
            case .span(_, let nodes, _): nodes.map(\.words).joined()
            case .whole: " "
            }
        }
    }

    private(set) var page = PageText()

    mutating func markup(_ text: some StringProtocol) { add([.markup(String(text))]) }

    mutating func textIsInCode() { page.leavesTextInCode = true }

    mutating func textStays(inKey key: String) { page.untranslatedKeys.append(key) }

    /// Adds a text of its own, such as an attribute, and returns the piece for it. `nil` when a person
    /// has nothing to read in it.
    mutating func passage(_ text: String, _ encoding: PageText.Encoding) -> PageText.Piece? {
        let words = Self.collapsed(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isReadable(words) else { return nil }
        return passage(words, spans: [], encoding)
    }

    private mutating func passage(_ text: String, spans: [PageText.Span], _ encoding: PageText.Encoding) -> PageText.Piece {
        page.passages.append(.init(text: text, spans: spans, encoding: encoding))
        return .passage(page.passages.count - 1)
    }

    mutating func add(_ pieces: [PageText.Piece]) {
        for piece in pieces {
            if case .markup(let new) = piece, case .markup(let last)? = page.pieces.last {
                page.pieces[page.pieces.count - 1] = .markup(last + new)
            } else {
                page.pieces.append(piece)
            }
        }
    }

    /// Adds a run of text that ends where a block starts or ends.
    mutating func run(_ items: [Item], _ encoding: PageText.Encoding) {
        guard !items.isEmpty else { return }
        // The ends that belong to each start. Markup whose other end isn't in this run is outside the
        // text, such as a link around a whole card.
        var ends: [Int: Int] = [:]
        var starts: [(name: String, index: Int)] = []
        for (index, item) in items.enumerated() {
            if case .open(let name, _) = item { starts.append((name, index)) }
            if case .close(let name, _) = item, let start = starts.lastIndex(where: { $0.name == name }) {
                ends[starts[start].index] = index
                starts.removeSubrange(start...)
            }
        }
        func nodes(_ range: Range<Int>) -> [Node] {
            var result: [Node] = []
            var index = range.lowerBound
            while index < range.upperBound {
                switch items[index] {
                case .text(let raw, let words): result.append(.text(raw: raw, words: words))
                case .whole(let pieces, let label): result.append(.whole(pieces, label: label))
                case .close(_, let text): result.append(.whole([.markup(text)], label: ""))
                case .open(_, let pieces):
                    if let end = ends[index], case .close(_, let close) = items[end] {
                        result.append(.span(pieces, nodes(index + 1..<end), close: close))
                        index = end
                    } else {
                        result.append(.whole(pieces, label: ""))
                    }
                }
                index += 1
            }
            return result
        }
        var part: [Node] = []
        var index = 0
        while index < items.count {
            let isOutside: Bool = switch items[index] {
            case .open: ends[index] == nil
            case .close: true
            case .text, .whole: false
            }
            let end = ends[index] ?? index
            let node = nodes(index..<end + 1)
            if isOutside {
                emit(part, encoding)
                part = []
                add(node.flatMap(\.pieces))
            } else {
                part += node
            }
            index = end + 1
        }
        emit(part, encoding)
    }

    private mutating func emit(_ nodes: [Node], _ encoding: PageText.Encoding) {
        guard let first = nodes.firstIndex(where: \.hasText), let last = nodes.lastIndex(where: \.hasText) else {
            return add(nodes.flatMap(\.pieces))
        }
        add(nodes[..<first].flatMap(\.pieces))
        defer { add(nodes[(last + 1)...].flatMap(\.pieces)) }
        if first == last, case .span(let open, let inner, let close) = nodes[first] {
            add(open)
            emit(inner, encoding)
            return markup(close)
        }
        let middle = nodes[first...last]
        guard Self.isReadable(middle.map(\.words).joined()) else { return add(middle.flatMap(\.pieces)) }

        var spans: [PageText.Span] = []
        func marked(_ nodes: some Sequence<Node>) -> String {
            nodes.map { node in
                switch node {
                case .text(_, let words): return words
                case .whole(let pieces, let label):
                    spans.append(.init(open: pieces, close: nil, label: label))
                    return "\(MarkedText.start)\(spans.count)\(MarkedText.end)"
                case .span(_, let inner, _) where !node.hasText:
                    spans.append(.init(open: node.pieces, close: nil, label: inner.isEmpty ? "" : "…"))
                    return "\(MarkedText.start)\(spans.count)\(MarkedText.end)"
                case .span(let open, let inner, let close):
                    spans.append(.init(open: open, close: close))
                    let mark = spans.count
                    return "\(MarkedText.start)\(mark) \(marked(inner))\(MarkedText.end)"
                }
            }.joined()
        }
        let text = Self.collapsed(marked(middle))
        let words = text.trimmingCharacters(in: Self.spaces)
        if text.first == " " { markup(" ") }
        add([passage(words, spans: spans, encoding)])
        if text.last == " " { markup(" ") }
    }

    private static let spaces = CharacterSet(charactersIn: " \t\r\n")

    /// `text` with each run of spaces and line breaks as one space, which is how a browser shows it.
    static func collapsed(_ text: String) -> String {
        var result = ""
        for character in text {
            if !character.isASCIISpace { result.append(character) } else if result.last != " " { result.append(" ") }
        }
        return result
    }

    /// Whether there is something to translate: words, and not only an address on the web.
    static func isReadable(_ text: String) -> Bool {
        guard text.contains(where: \.isLetter), !text.contains(MarkedText.start), !text.contains(MarkedText.end) else { return false }
        return text.wholeMatch(of: /\s*(?:[a-z][a-z0-9+.\-]*:\/\/\S+|\/\S*|[^\s@]+@[^\s@]+\.[^\s@]+)\s*/.ignoresCase()) == nil
    }
}

extension Character {
    /// A space, a tab or a line break, and not a space that somebody put there to keep words together.
    var isASCIISpace: Bool { isASCII && isWhitespace }
}

// MARK: - HTML and Astro

/// Reads HTML, and the template part of an `.astro` file, into a ``PageTextBuilder``.
struct MarkupReader {
    private let text: [Character]
    private let hasExpressions: Bool
    private var position = 0

    init(_ text: some Sequence<Character>, hasExpressions: Bool) {
        self.text = Array(text)
        self.hasExpressions = hasExpressions
    }

    /// Elements inside a sentence. Every other one starts a passage of its own.
    private static let inline: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "cite", "data", "del", "dfn", "em", "i", "ins", "mark", "q", "s", "small", "span", "strong",
        "sub", "sup", "time", "u",
    ]
    /// Elements inside a sentence that stay as they are, with their content.
    private static let inlineCode: Set<String> = ["code", "kbd", "samp", "var", "svg", "math"]
    /// Elements whose content isn't text to read.
    private static let code: Set<String> = ["script", "style", "pre", "textarea", "iframe", "object", "template", "noscript"]
    /// The ones of both kinds that a visitor sees as they are written.
    private static let shownCode: Set<String> = ["code", "kbd", "samp", "var", "pre", "textarea"]
    private static let void: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
    ]
    private static let inlineVoid: Set<String> = ["img", "wbr"]
    /// The attributes that a visitor sees or hears.
    private static let attributes: Set<String> = ["alt", "title", "placeholder", "aria-label", "aria-description"]
    /// What the template's components call the texts that they show.
    private static let properties: Set<String> = attributes.union([
        "description", "caption", "heading", "subtitle", "summary", "label", "text", "imageAlt", "tagline",
    ])

    struct Tag {
        var name = ""
        var isClosing = false
        var isEmpty = false
        var staysUntranslated = false
        var pieces: [PageText.Piece] = []

        var isComponent: Bool { name.first?.isUppercase == true || name.contains(".") }
    }

    mutating func read(into builder: inout PageTextBuilder) {
        let encoding = PageText.Encoding.html(hasExpressions: hasExpressions)
        var items: [PageTextBuilder.Item] = []
        func flush() {
            builder.run(items, encoding)
            items = []
        }
        while position < text.count {
            switch text[position] {
            case "<":
                if let item = inlineItem(into: &builder) {
                    items.append(item)
                } else if let comment = comment() {
                    items.append(.whole([.markup(comment)], label: ""))
                } else if let tag = tag(into: &builder) {
                    flush()
                    builder.add(tag.pieces)
                    if !tag.isClosing, !tag.isEmpty, Self.code.contains(tag.name) || tag.staysUntranslated {
                        let content = content(of: tag.name)
                        builder.add([Self.shownCode.contains(tag.name) ? .shown(content) : .markup(content)])
                    }
                } else {
                    items.append(character())
                }
            case "{" where hasExpressions:
                items.append(expression(into: &builder))
            case "&":
                items.append(entity())
            default:
                let start = position
                while position < text.count, !"<&{".contains(text[position]) { position += 1 }
                if start == position { items.append(character()) } else {
                    let words = String(text[start..<position])
                    items.append(.text(raw: words, words: words))
                }
            }
        }
        flush()
    }

    private mutating func character() -> PageTextBuilder.Item {
        defer { position += 1 }
        return .text(raw: String(text[position]), words: String(text[position]))
    }

    // MARK: Tags

    /// The markup at `start` when it belongs in a sentence, for the Markdown reader.
    static func inlineItem(
        in text: [Character], at start: inout Int, hasExpressions: Bool, into builder: inout PageTextBuilder
    ) -> PageTextBuilder.Item? {
        var reader = MarkupReader(text, hasExpressions: hasExpressions)
        reader.position = start
        let item: PageTextBuilder.Item? = switch text[start] {
        case "{": hasExpressions ? reader.expression(into: &builder) : nil
        case "&": reader.entity()
        default:
            reader.inlineItem(into: &builder) ?? reader.comment().map { .whole([.markup($0)], label: "") }
                ?? reader.tag(into: &builder).map { .whole($0.pieces, label: "") }
        }
        if item != nil { start = reader.position }
        return item
    }

    /// The name of the tag at the start of `text`, or `nil` when it has none.
    static func tagName(atStartOf text: some Sequence<Character>) -> String? {
        var rest = Array(text.prefix(80))[...]
        guard rest.popFirst() == "<" else { return nil }
        if rest.first == "/" { rest.removeFirst() }
        let name = String(rest.prefix { $0.isLetter || $0.isNumber || "-_.".contains($0) })
        let next = rest.dropFirst(name.count).first ?? " "
        return name.first?.isLetter == true && (next.isWhitespace || ">/".contains(next)) ? name : nil
    }

    static func isInline(_ name: String) -> Bool {
        inline.contains(name) || inlineCode.contains(name) || inlineVoid.contains(name)
    }

    static func isCode(_ name: String) -> Bool { code.contains(name) }

    private mutating func inlineItem(into builder: inout PageTextBuilder) -> PageTextBuilder.Item? {
        guard let name = Self.tagName(atStartOf: text[position...]), Self.isInline(name), let tag = tag(into: &builder) else { return nil }
        if Self.inlineVoid.contains(name) { return .whole(tag.pieces, label: "") }
        if tag.isClosing { return .close(name: name, tag.markup) }
        if tag.isEmpty { return .whole(tag.pieces, label: "") }
        guard Self.inlineCode.contains(name) || tag.staysUntranslated else { return .open(name: name, tag.pieces) }
        let content = content(of: name)
        let label = ["svg", "math"].contains(name) ? "" : content.replacing(/<[^>]*>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .whole(tag.pieces + [Self.shownCode.contains(name) ? .shown(content) : .markup(content)], label: label)
    }

    private mutating func comment() -> String? {
        for (start, end) in [("<!--", "-->"), ("<!", ">")] where text[position...].starts(with: start) {
            return take(through: end)
        }
        return nil
    }

    /// Everything up to and with the end tag of `name`, whose start tag was just read.
    private mutating func content(of name: String) -> String {
        let start = position
        var depth = 1
        while position < text.count {
            guard text[position] == "<", Self.tagName(atStartOf: text[position...]) == name else { position += 1; continue }
            let isClosing = position + 1 < text.count && text[position + 1] == "/"
            // A script or style can have the text of a start tag in it.
            if !isClosing, ["script", "style", "textarea"].contains(name) { position += 1; continue }
            let tag = take(through: ">")
            depth += isClosing ? -1 : tag.hasSuffix("/>") ? 0 : 1
            if depth == 0 { break }
        }
        return String(text[start..<position])
    }

    private mutating func take(through end: String) -> String {
        let start = position
        while position < text.count, !text[position...].starts(with: end) { position += 1 }
        position = min(position + end.count, text.count)
        return String(text[start..<position])
    }

    /// The tag here, with a passage for each attribute that a person reads. `nil` for a `<` that is text.
    private mutating func tag(into builder: inout PageTextBuilder) -> Tag? {
        let start = position
        var tag = Tag()
        if text[position...].starts(with: "<>") || text[position...].starts(with: "</>") {
            tag.pieces = [.markup(take(through: ">"))]
            return tag
        }
        guard let name = Self.tagName(atStartOf: text[position...]) else { return nil }
        tag.name = name
        tag.isClosing = text[position + 1] == "/"
        position += name.count + (tag.isClosing ? 2 : 1)
        var markup = String(text[start..<position])
        while position < text.count, text[position] != ">" {
            if text[position].isWhitespace || text[position] == "/" {
                markup.append(text[position])
                position += 1
                continue
            }
            let attribute = attribute()
            if attribute.name == "translate", attribute.text == "no" { tag.staysUntranslated = true }
            if attribute.name == "is:raw" { tag.staysUntranslated = true }
            let names = tag.isComponent ? Self.properties : Self.attributes
            if names.contains(attribute.name), let text = attribute.text, !(tag.isComponent && Self.isKey(text)),
               let piece = builder.passage(
                   text, tag.isComponent ? .property(name: attribute.name) : .attribute(name: attribute.name)) {
                tag.pieces += [.markup(markup), piece]
                markup = ""
            } else {
                markup += attribute.raw
            }
        }
        tag.isEmpty = markup.hasSuffix("/") || Self.void.contains(name)
        if position < text.count {
            markup.append(">")
            position += 1
        }
        tag.pieces.append(.markup(markup))
        return tag
    }

    /// A value such as `primary` or `card-2` is a setting of a component and not a text.
    private static func isKey(_ text: String) -> Bool { text.wholeMatch(of: /[a-z0-9]+(?:[\-_][a-z0-9]+)*/) != nil }

    /// An attribute as the file has it, and its text when that is written out.
    private mutating func attribute() -> (name: String, text: String?, raw: String) {
        let start = position
        func raw() -> String { String(text[start..<position]) }
        if text[position] == "{" {
            skipExpression()
            return ("", nil, raw())
        }
        while position < text.count, !text[position].isWhitespace, !"=>/".contains(text[position]) { position += 1 }
        if position == start { position += 1 }
        let name = raw()
        var value = position
        while value < text.count, text[value].isWhitespace { value += 1 }
        guard value < text.count, text[value] == "=" else { return (name, nil, name) }
        position = value + 1
        while position < text.count, text[position].isWhitespace { position += 1 }
        guard position < text.count else { return (name, nil, raw()) }
        let first = text[position]
        let valueStart = position
        switch first {
        case "\"", "'":
            position += 1
            while position < text.count, text[position] != first { position += 1 }
            let words = String(text[valueStart + 1..<position])
            position = min(position + 1, text.count)
            return (name, decodeHTMLEntities(words), raw())
        case "{":
            skipExpression()
            return (name, Self.literal(text[valueStart + 1..<max(valueStart + 1, position - 1)]), raw())
        case "`":
            position += 1
            while position < text.count, text[position] != "`" { position += 1 }
            position = min(position + 1, text.count)
            return (name, nil, raw())
        default:
            while position < text.count, !text[position].isWhitespace, text[position] != ">" { position += 1 }
            return (name, nil, raw())
        }
    }

    // MARK: Expressions and entities

    private mutating func expression(into builder: inout PageTextBuilder) -> PageTextBuilder.Item {
        let start = position
        skipExpression()
        let raw = String(text[start..<position])
        let code = text[start + 1..<max(start + 1, position - 1)]
        if let words = Self.literal(code) { return .text(raw: raw, words: words) }
        let isComment = String(code).wholeMatch(of: /\s*\/\*(?s:.)*\*\/\s*/) != nil
        if !isComment, PageText.codeHasText(String(code)) { builder.textIsInCode() }
        return .whole([.markup(raw)], label: isComment || raw.count > 30 ? "" : raw)
    }

    /// The text of code that is only a string, such as `{" "}`.
    private static func literal(_ code: some Sequence<Character>) -> String? {
        let code = String(code).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let quote = code.first, "\"'`".contains(quote), code.count > 1, code.last == quote else { return nil }
        let inner = code.dropFirst().dropLast()
        if quote == "\"" { return try? JSONDecoder().decode(String.self, from: Data(code.utf8)) }
        return inner.contains(quote) || inner.contains("\\") || inner.contains("${") ? nil : String(inner)
    }

    /// Moves to the end of the `{…}` here. A brace in a string or a comment doesn't count.
    private mutating func skipExpression() {
        var depth = 0
        while position < text.count {
            let character = text[position]
            position += 1
            switch character {
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return }
            case "\"", "`": skipString(character)
            // In the text of an element, an apostrophe starts no string: `{ok && <p>It's</p>}`.
            case "'": if isCodeQuote(at: position - 1) { skipString(character) }
            case "/" where position < text.count && text[position] == "*": position -= 1; _ = take(through: "*/")
            default: break
            }
        }
    }

    private func isCodeQuote(at index: Int) -> Bool {
        var before = index - 1
        while before > 0, text[before].isWhitespace { before -= 1 }
        return before >= 0 && "{([,=:?&|+!<>".contains(text[before]) || text[max(0, before)] == "n" && index - before > 1
    }

    private mutating func skipString(_ quote: Character) {
        let start = position
        while position < text.count, text[position] != quote {
            // A string with no end on its line is an apostrophe or an inch mark in text.
            if quote != "`", text[position].isNewline { position = start; return }
            position += text[position] == "\\" ? 2 : 1
        }
        position = min(position + 1, text.count)
    }

    private mutating func entity() -> PageTextBuilder.Item {
        let body = text[position...].dropFirst().prefix(32)
        guard let end = body.firstIndex(of: ";"), end > position + 1,
              text[position + 1..<end].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "#") }) else { return character() }
        let raw = String(text[position...end])
        position = end + 1
        let words = raw == "&nbsp;" ? "\u{00A0}" : decodeHTMLEntities(raw)
        // A name that isn't known here stays as it is in the file.
        return words == raw ? .whole([.markup(raw)], label: "…") : .text(raw: raw, words: words)
    }
}

extension MarkupReader.Tag {
    fileprivate var markup: String { pieces.map { if case .markup(let text) = $0 { text } else { "" } }.joined() }
}

extension PageText {
    /// Whether `code` has words that a visitor reads: the text of an element, or a string with a space.
    static func codeHasText(_ code: String) -> Bool {
        code.contains(/>[^<>{}=;]*\p{L}{2}[^<>{}=;]*<\//) || code.contains(/"[^"\n\/]*\p{L}{2} \p{L}[^"\n]*"|'[^'\n\/]*\p{L}{2} \p{L}[^'\n]*'/)
    }
}
