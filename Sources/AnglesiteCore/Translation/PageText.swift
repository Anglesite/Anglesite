import Foundation

/// The text of a page that a person reads, taken out of its markup so that it can be translated and
/// put back (#2947).
///
/// A page is a list of pieces: markup, which goes into the translated page as it is, and passages. So
/// the structure, the links and the code of the page can't change, whatever a translation says. Markup
/// inside a sentence, such as a link, is in the passage as a numbered mark: `Read ⟦1 our menu⟧ first.`
/// A translation can move a mark to another place in the sentence, and `render` refuses one that
/// loses it.
public struct PageText: Sendable {
    /// A heading, a paragraph, a list item or an attribute such as an image's description.
    public struct Passage: Sendable, Equatable {
        /// The text, with a mark for each piece of markup in it.
        public let text: String
        let spans: [Span]
        let encoding: Encoding
    }

    enum Piece: Sendable, Equatable {
        /// What comes before the body: the front matter, or the code of an `.astro` file.
        case head(String)
        case markup(String)
        /// Something that a visitor reads as it is written, such as a code sample. No address in it is
        /// a reference of the page.
        case shown(String)
        case passage(Int)
    }

    /// Markup in a passage. A span with text in it, such as a link, has an end. One that is whole, such
    /// as inline code, stays as it is.
    struct Span: Sendable, Equatable {
        let open: [Piece]
        let close: String?
        /// What a whole span shows, for a translator that reads the sentence.
        var label = ""
        var isWhole: Bool { close == nil }
    }

    /// How a passage is written in the page's file.
    enum Encoding: Sendable, Equatable {
        case html(hasExpressions: Bool)
        /// `plain` has the special characters that the page's author wrote without a backslash.
        case markdown(plain: Set<Character>, isCell: Bool, hasExpressions: Bool)
        /// `name="text"` on an HTML element, and the same on a component, which takes the text as it is.
        case attribute(name: String)
        case property(name: String)
        /// The value of a front matter key, which ``PageTranslator`` writes.
        case frontmatter(key: String)
    }

    /// The passages, in the order of the page.
    public internal(set) var passages: [Passage] = []
    /// Whether the page's code has text that isn't in ``passages``, such as a list in a script.
    public internal(set) var leavesTextInCode = false
    /// The front matter keys with text that isn't in ``passages``, such as `tags` or `location`.
    public internal(set) var untranslatedKeys: [String] = []
    var pieces: [Piece] = []

    /// A page with no text.
    public init() {}

    /// The page with each passage replaced, without its front matter values.
    ///
    /// - Parameter translations: One text for each of ``passages``, with the same marks.
    /// - Returns: `nil` when a text is missing or has other marks than its passage.
    func render(_ translations: [String]) -> String? {
        guard translations.count == passages.count else { return nil }
        func text(_ pieces: [Piece]) -> String? {
            var result = ""
            for piece in pieces {
                switch piece {
                case .head(let markup), .markup(let markup), .shown(let markup): result += markup
                case .passage(let index):
                    guard let passage = passage(index) else { return nil }
                    result += passage
                }
            }
            return result
        }
        func passage(_ index: Int) -> String? {
            let passage = passages[index]
            guard let parts = MarkedText.parts(of: translations[index]), passage.hasMarks(of: parts) else { return nil }
            var result = ""
            var open: [Int] = []
            for (position, part) in parts.enumerated() {
                switch part {
                case .text(let words): result += passage.encoding.encoded(words, isFirst: position == 0)
                case .whole(let mark), .open(let mark):
                    guard let markup = text(passage.spans[mark - 1].open) else { return nil }
                    result += markup
                    if case .open = part { open.append(mark) }
                case .close: result += passage.spans[open.removeLast() - 1].close ?? ""
                }
            }
            return passage.encoding.wrapped(result)
        }
        return text(pieces)
    }

    /// The page with its markup changed: what comes before the body by `head`, and the rest by `body`.
    /// The passages and the code that it shows stay.
    func changingMarkup(head: (String) -> String, body: (String) -> String) -> PageText {
        func changed(_ pieces: [Piece]) -> [Piece] {
            pieces.map { piece in
                switch piece {
                case .head(let text): .head(head(text))
                case .markup(let text): .markup(body(text))
                case .shown, .passage: piece
                }
            }
        }
        var page = self
        page.pieces = changed(pieces)
        page.passages = passages.map { passage in
            let spans = passage.spans.map { Span(open: changed($0.open), close: $0.close.map(body), label: $0.label) }
            return Passage(text: passage.text, spans: spans, encoding: passage.encoding)
        }
        return page
    }
}

// MARK: - Marks

/// Text with numbered marks: `⟦1 words⟧` around words, `⟦2⟧` for something that has none to translate.
enum MarkedText {
    enum Part: Equatable {
        case text(String)
        case open(Int)
        case close
        case whole(Int)
    }

    static let start: Character = "⟦"
    static let end: Character = "⟧"

    /// The parts of `text`, or `nil` when a mark isn't complete.
    static func parts(of text: String) -> [Part]? {
        var parts: [Part] = []
        var words = ""
        var depth = 0
        var rest = Substring(text)
        func flush() {
            if !words.isEmpty { parts.append(.text(words)) }
            words = ""
        }
        while let character = rest.popFirst() {
            if character == start {
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                guard let number = Int(digits) else { return nil }
                rest = rest.dropFirst(digits.count)
                flush()
                if rest.first == end {
                    rest.removeFirst()
                    parts.append(.whole(number))
                } else {
                    guard rest.first?.isWhitespace == true else { return nil }
                    rest.removeFirst()
                    parts.append(.open(number))
                    depth += 1
                }
            } else if character == end {
                guard depth > 0 else { return nil }
                flush()
                parts.append(.close)
                depth -= 1
            } else {
                words.append(character)
            }
        }
        flush()
        return depth == 0 ? parts : nil
    }

    /// `parts` with the space at the edge of a mark's words outside the mark.
    static func withSpacesOutside(_ parts: [Part]) -> [Part] {
        var result: [Part] = []
        for part in parts {
            switch part {
            case .text(let words):
                let space = words.prefix(while: \.isWhitespace)
                let firstOpen = (result.lastIndex { if case .open = $0 { false } else { true } } ?? -1) + 1
                guard !space.isEmpty, firstOpen < result.count else { result.append(part); continue }
                result.insert(.text(String(space)), at: firstOpen)
                if space.count < words.count { result.append(.text(String(words.dropFirst(space.count)))) }
            case .close:
                guard case .text(let words)? = result.last, words.last?.isWhitespace == true else { result.append(part); continue }
                let kept = words.reversed().drop(while: \.isWhitespace).reversed()
                result.removeLast()
                if !kept.isEmpty { result.append(.text(String(kept))) }
                result += [.close, .text(String(words.dropFirst(kept.count)))]
            case .open, .whole:
                result.append(part)
            }
        }
        return result
    }

    static func text(of parts: [Part]) -> String {
        parts.map { part in
            switch part {
            case .text(let words): words
            case .open(let mark): "\(start)\(mark) "
            case .close: String(end)
            case .whole(let mark): "\(start)\(mark)\(end)"
            }
        }.joined()
    }
}

extension PageText.Passage {
    /// Whether `parts` have each mark of this passage one time, in the same one of its two forms.
    func hasMarks(of parts: [MarkedText.Part]) -> Bool {
        var found: [Int: Bool] = [:]
        for (index, part) in parts.enumerated() {
            switch part {
            case .text: continue
            // A link with no words can't be seen.
            case .close: if case .open? = parts[..<index].last { return false }
            case .open(let mark): if found.updateValue(false, forKey: mark) != nil { return false }
            case .whole(let mark): if found.updateValue(true, forKey: mark) != nil { return false }
            }
        }
        return found.count == spans.count && spans.enumerated().allSatisfy { found[$0.offset + 1] == $0.element.isWhole }
    }

    /// Whether `translation` can take the place of this passage: it has words, and the same marks.
    public func accepts(_ translation: String) -> Bool {
        guard let parts = MarkedText.parts(of: translation), hasMarks(of: parts) else { return false }
        return parts.contains { if case .text(let words) = $0 { words.contains { !$0.isWhitespace } } else { false } }
    }

    /// Whether the numbers in `translation` are the ones in this passage. A wrong price or phone number
    /// is easy to read over. `1,000` and `1.000` count as the same.
    public func hasNumbers(of translation: String) -> Bool { Self.numbers(in: text) == Self.numbers(in: translation) }

    private static func numbers(in text: String) -> [String] {
        let words = (MarkedText.parts(of: text) ?? []).map { if case .text(let words) = $0 { words } else { "\n" } }.joined()
        return words.matches(of: /\d(?:[\d.,:\u{00A0}\u{202F}]*\d)?/).map { String($0.output.filter(\.isNumber)) }.sorted()
    }

    // MARK: For a translator

    /// The passage with a link attribute for each mark. A translator that keeps links in their place
    /// keeps the marks with them. The link of something that stays as it is has the scheme
    /// ``PageTranslator/keptScheme``.
    var attributed: AttributedString {
        var result = AttributedString()
        var open: [Int] = []
        for part in MarkedText.parts(of: text) ?? [] {
            var mark = open.last
            var scheme = "mark"
            let words: String
            switch part {
            case .text(let text): words = text
            case .open(let number): open.append(number); continue
            case .close: open.removeLast(); continue
            case .whole(let number):
                mark = number
                scheme = PageTranslator.keptScheme
                let label = spans[number - 1].label
                words = label.isEmpty ? "…" : label
            }
            var run = AttributedString(words)
            run.link = mark.flatMap { URL(string: "\(scheme):\($0)") }
            result += run
        }
        return result
    }

    /// The text of a translation of ``attributed``, with its marks. `nil` when a mark is lost or is in
    /// two places.
    func text(from translation: AttributedString) -> String? {
        var parents: [Int: [Int]] = [:]
        var open: [Int] = []
        for part in MarkedText.parts(of: text) ?? [] {
            switch part {
            case .text: continue
            case .open(let mark): open.append(mark); parents[mark] = open
            case .close: open.removeLast()
            case .whole(let mark): parents[mark] = open + [mark]
            }
        }
        // Each run as its words and the marks around it, from the outside in.
        var runs: [(words: String, path: [Int])] = []
        for (link, range) in translation.runs[\.link] {
            let words = String(translation[range].characters).filter { $0 != MarkedText.start && $0 != MarkedText.end }
            let mark = link.flatMap { link in link.absoluteString.split(separator: ":").last.flatMap { Int($0) } }
            let path = mark.map { parents[$0] ?? [] } ?? []
            guard mark == nil || !path.isEmpty else { return nil }
            if let last = runs.last, last.path == path { runs[runs.count - 1].words += words } else { runs.append((words, path)) }
        }
        var parts: [MarkedText.Part] = []
        var path: [Int] = []
        for run in runs {
            let shared = zip(path, run.path).prefix { $0 == $1 }.count
            parts += Array(repeating: .close, count: path.count - shared)
            path = run.path
            let isWhole = path.last.map { spans[$0 - 1].isWhole } ?? false
            if isWhole { path.removeLast() }
            parts += path.dropFirst(shared).map { .open($0) }
            parts.append(isWhole ? .whole(run.path[path.count]) : .text(run.words))
        }
        parts += Array(repeating: .close, count: path.count)
        let text = MarkedText.text(of: MarkedText.withSpacesOutside(parts))
        return accepts(text) ? text : nil
    }

    /// The words between the marks, for a translator that lost them: each can be translated alone.
    var words: [String] {
        (MarkedText.parts(of: text) ?? []).compactMap { if case .text(let words) = $0, words.contains(where: \.isLetter) { words } else { nil } }
    }

    /// The passage with each of ``words`` replaced. The spaces around them stay.
    func text(fromWords translations: [String]) -> String? {
        var rest = translations[...]
        let parts = (MarkedText.parts(of: text) ?? []).map { part -> MarkedText.Part in
            guard case .text(let words) = part, words.contains(where: \.isLetter), let translation = rest.popFirst() else { return part }
            let start = words.prefix(while: \.isWhitespace), end = String(words.reversed().prefix(while: \.isWhitespace).reversed())
            let marks: Set<Character> = [MarkedText.start, MarkedText.end]
            return .text(start + translation.filter { !marks.contains($0) }.trimmingCharacters(in: .whitespaces) + end)
        }
        let text = MarkedText.text(of: parts)
        return rest.isEmpty && accepts(text) ? text : nil
    }
}

// MARK: - Writing

extension PageText.Encoding {
    func encoded(_ words: String, isFirst: Bool) -> String {
        switch self {
        case .html(let hasExpressions):
            let text = ContentScaffold.escapeHTML(words)
            return hasExpressions ? Self.escapeBraces(text) : text
        case .markdown(let plain, let isCell, let hasExpressions):
            var special: Set<Character> = ["\\", "*", "_", "`", "[", "]", "<"]
            if isCell { special.insert("|") }
            special.subtract(plain)
            var text = ""
            // What starts a block at the start of a line: a list, a heading or a quote.
            if isFirst, let first = words.first, "#>+-=~".contains(first) { text = "\\" }
            let number = isFirst ? words.prefix(while: \.isNumber).count : 0
            for (index, character) in words.enumerated() {
                if special.contains(character) || (index == number && number > 0 && ".)".contains(character)) { text += "\\" }
                text.append(character)
            }
            // `&lt;` as words, and not as the character that it stands for.
            text = text.replacing(/&(?=#?[A-Za-z0-9]+;)/, with: "\\&")
            return hasExpressions ? Self.escapeBraces(text) : text
        case .attribute, .property, .frontmatter:
            return words
        }
    }

    func wrapped(_ text: String) -> String {
        switch self {
        case .html, .markdown, .frontmatter: text
        case .attribute(let name): "\(name)=\"\(ContentScaffold.escapeAttr(text))\""
        case .property(let name): ContentScaffold.componentProp(name, text)
        }
    }

    /// A brace starts an expression in an `.astro` or `.mdx` file.
    private static func escapeBraces(_ text: String) -> String {
        text.replacingOccurrences(of: "{", with: "&#123;").replacingOccurrences(of: "}", with: "&#125;")
    }
}
