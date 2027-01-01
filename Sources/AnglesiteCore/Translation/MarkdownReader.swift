import Foundation

/// Reads the body of a Markdown file into a ``PageTextBuilder``.
///
/// It knows the blocks and the marks inside a line that a page's text is made of. Something that it
/// doesn't know stays in the text as it is written, and the owner sees it there.
struct MarkdownReader {
    private let lines: [Substring]
    private let hasExpressions: Bool
    private let definitions: Set<String>
    private var index = 0
    private var isInList = false

    /// - Parameters:
    ///   - text: The file without its front matter, with `\n` line breaks.
    ///   - hasExpressions: Whether it is MDX.
    init(_ text: String, hasExpressions: Bool) {
        lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        self.hasExpressions = hasExpressions
        definitions = Set(text.matches(of: /(?m)^ {0,3}\[([^\]\^][^\]]*)\]:/).map { Self.reference($0.1) })
    }

    private static func reference(_ text: some StringProtocol) -> String { PageTextBuilder.collapsed(text.lowercased()) }

    mutating func read(into builder: inout PageTextBuilder) {
        while index < lines.count {
            block(into: &builder)
        }
    }

    // MARK: Blocks

    private var line: Substring { lines[index] }

    /// The line break after a line. The last line has none.
    private func lineEnd(_ index: Int) -> String { index + 1 < lines.count ? "\n" : "" }

    private mutating func markupLine(into builder: inout PageTextBuilder) {
        builder.markup(line + lineEnd(index))
        index += 1
    }

    private mutating func codeLine(into builder: inout PageTextBuilder) {
        builder.add([.shown(line + lineEnd(index))])
        index += 1
    }

    /// The quote marks, list marks and spaces that `line` starts with.
    private static func prefix(of line: Substring) -> Substring {
        line.prefixMatch(of: /(?:[ \t]*(?:>|(?:[\-*+]|\d{1,9}[.)])(?=[ \t])(?:[ \t]+\[[ xX]\](?=[ \t]))?))*[ \t]*/)?.output ?? ""
    }

    private static func isRule(_ line: Substring) -> Bool { line.wholeMatch(of: /[ \t>]*(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})/) != nil }
    private static func isTableRule(_ line: Substring) -> Bool {
        line.contains("-") && line.contains("|") && line.wholeMatch(of: /[ \t>]*\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*/) != nil
    }

    private static func startsBlock(_ content: Substring) -> Bool {
        content.prefixMatch(of: /#{1,6}(?:[ \t]|$)|```|~~~/) != nil || isHTMLBlock(content)
    }

    /// Whether an HTML block starts here, which Markdown leaves alone until a blank line.
    private static func isHTMLBlock(_ content: Substring) -> Bool {
        if content.hasPrefix("<!--") { return true }
        guard let name = MarkupReader.tagName(atStartOf: content) else { return false }
        return !MarkupReader.isInline(name) || content.wholeMatch(of: /<[^<>]*>[ \t]*/) != nil
    }

    private mutating func block(into builder: inout PageTextBuilder) {
        let prefix = Self.prefix(of: line)
        let content = line.dropFirst(prefix.count)
        if content.allSatisfy(\.isWhitespace) || Self.isRule(line) || content.wholeMatch(of: /=+[ \t]*/) != nil {
            return markupLine(into: &builder)
        }
        let isListItem = prefix.contains { !$0.isWhitespace && $0 != ">" }
        if isListItem { isInList = true } else if prefix.isEmpty { isInList = false }
        if !isInList, !prefix.contains(">"), prefix.hasPrefix("    ") || prefix.contains("\t") { return codeLine(into: &builder) }
        if prefix.isEmpty, hasExpressions, content.hasPrefix("import ") || content.hasPrefix("export ") {
            while index < lines.count, !line.isEmpty { markupLine(into: &builder) }
            return
        }
        if let fence = content.prefixMatch(of: /`{3,}|~{3,}/)?.output {
            codeLine(into: &builder)
            while index < lines.count {
                let isEnd = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t>")).wholeMatch(of: /(`{3,}|~{3,})/)
                    .map { $0.1.count >= fence.count && $0.1.first == fence.first } ?? false
                codeLine(into: &builder)
                if isEnd { break }
            }
            return
        }
        if Self.isHTMLBlock(content) { return html(into: &builder) }
        if let heading = content.prefixMatch(of: /#{1,6}[ \t]+/)?.output {
            builder.markup(prefix + heading)
            let text = content.dropFirst(heading.count)
            let end = text.firstMatch(of: /(?:[ \t]+#+)?[ \t]*$/)?.output ?? ""
            inline(String(text.dropLast(end.count)), into: &builder)
            builder.markup(end + lineEnd(index))
            index += 1
            return
        }
        if let definition = content.prefixMatch(of: /\[(\^?)[^\]]+\]:[ \t]*/) {
            // The text of a footnote is read. A link's address isn't.
            guard !definition.1.isEmpty else { return markupLine(into: &builder) }
            builder.markup(prefix + definition.0)
            return paragraph(from: content.dropFirst(definition.0.count), into: &builder)
        }
        if index + 1 < lines.count, content.contains("|"), Self.isTableRule(lines[index + 1]) { return table(into: &builder) }
        builder.markup(prefix)
        paragraph(from: content, into: &builder)
    }

    private mutating func html(into builder: inout PageTextBuilder) {
        let content = line.dropFirst(Self.prefix(of: line).count)
        let name = MarkupReader.tagName(atStartOf: content) ?? ""
        let end: String? = content.hasPrefix("<!--") ? "-->" : MarkupReader.isCode(name) ? "</\(name)>" : nil
        var block: [Substring] = []
        while index < lines.count {
            if end == nil, line.allSatisfy(\.isWhitespace) { break }
            block.append(line)
            index += 1
            if let end, block.last?.contains(end) == true { break }
        }
        var reader = MarkupReader(block.joined(separator: "\n"), hasExpressions: hasExpressions)
        reader.read(into: &builder)
        builder.markup(lineEnd(index - 1))
    }

    private mutating func table(into builder: inout PageTextBuilder) {
        let rule = index + 1
        while index < lines.count, !line.allSatisfy(\.isWhitespace), line.contains("|") {
            if index == rule { markupLine(into: &builder); continue }
            var cell = ""
            var isCode = false
            func flush(_ builder: inout PageTextBuilder) {
                let start = cell.prefix(while: \.isWhitespace)
                builder.markup(start)
                inline(String(cell.dropFirst(start.count)), isCell: true, into: &builder)
                cell = ""
            }
            var rest = line[...]
            while let character = rest.popFirst() {
                if character == "\\", let next = rest.popFirst() { cell += ["\\", next]; continue }
                if character == "`" { isCode.toggle() }
                if character == "|", !isCode { flush(&builder); builder.markup("|") } else { cell.append(character) }
            }
            flush(&builder)
            builder.markup(lineEnd(index))
            index += 1
        }
    }

    /// Reads a paragraph whose first line has `first` after its prefix. A translation of it is one line.
    private mutating func paragraph(from first: Substring, into builder: inout PageTextBuilder) {
        var text = ""
        var next = first
        while true {
            let hardBreak = next.firstMatch(of: /(?:[ ]{2,}|\\)$/)?.output
            text += next.dropLast(hardBreak?.count ?? 0)
            let end = lineEnd(index)
            index += 1
            guard index < lines.count else { break }
            let prefix = Self.prefix(of: line)
            let content = line.dropFirst(prefix.count)
            let isListItem = prefix.contains { !$0.isWhitespace && $0 != ">" }
            if content.allSatisfy(\.isWhitespace) || isListItem || Self.startsBlock(content) || Self.isRule(line)
                || content.wholeMatch(of: /(?:=+|-+)[ \t]*/) != nil {
                inline(text, into: &builder)
                return builder.markup((hardBreak ?? "") + end)
            }
            if let hardBreak {
                inline(text, into: &builder)
                builder.markup(hardBreak + end + prefix)
                text = ""
            } else {
                text += " "
            }
            next = content
        }
        inline(text, into: &builder)
    }

    // MARK: Inside a line

    private func inline(_ text: String, isCell: Bool = false, into builder: inout PageTextBuilder) {
        var plain: Set<Character> = []
        let items = items(in: Array(text), plain: &plain, into: &builder)
        builder.run(items, .markdown(plain: plain, isCell: isCell, hasExpressions: hasExpressions))
    }

    private func items(
        in text: [Character], plain: inout Set<Character>, into builder: inout PageTextBuilder
    ) -> [PageTextBuilder.Item] {
        var items: [PageTextBuilder.Item] = []
        var words = ""
        func flush() {
            if !words.isEmpty { items.append(.text(raw: words, words: words)) }
            words = ""
        }
        var position = 0
        while position < text.count {
            let character = text[position]
            switch character {
            case "\\" where position + 1 < text.count && text[position + 1].isASCII && (text[position + 1].isPunctuation || text[position + 1].isSymbol):
                flush()
                items.append(.text(raw: String(text[position...position + 1]), words: String(text[position + 1])))
                position += 2
                continue
            case "`":
                let count = text[position...].prefix { $0 == "`" }.count
                if let end = Self.run(of: "`", count: count, in: text, from: position + count) {
                    flush()
                    let code = String(text[position + count..<end])
                    items.append(.whole([.shown(String(text[position..<end + count]))], label: code.trimmingCharacters(in: .whitespaces)))
                    position = end + count
                    continue
                }
                plain.insert("`")
                words += String(repeating: "`", count: count)
                position += count
                continue
            case "!" where position + 1 < text.count && text[position + 1] == "[":
                if let image = link(in: text, at: position + 1) {
                    flush()
                    let alt = String(text[position + 2..<image.textEnd])
                    let end = String(text[image.textEnd..<image.end])
                    let special: Set<Character> = ["*", "_", "`", "[", "]", "\\", "<", "&"]
                    let passage = image.needsText ? nil : alt.contains(where: special.contains) ? nil
                        : builder.passage(alt, .markdown(plain: [], isCell: false, hasExpressions: hasExpressions))
                    items.append(.whole([.markup("!["), passage ?? .markup(alt), .markup(end)], label: ""))
                    position = image.end
                    continue
                }
            case "[":
                if text[position...].starts(with: "[^"), let end = text[position...].firstIndex(of: "]") {
                    flush()
                    items.append(.whole([.markup(String(text[position...end]))], label: ""))
                    position = end + 1
                    continue
                }
                if let link = link(in: text, at: position) {
                    flush()
                    let name = "link\(position)"
                    let inner = Array(text[position + 1..<link.textEnd])
                    items.append(.open(name: name, [.markup("[")]))
                    items += self.items(in: inner, plain: &plain, into: &builder)
                    // `[text]` alone takes its address from the text, which changes.
                    let end = link.needsText ? "][\(String(inner))]" : String(text[link.textEnd..<link.end])
                    items.append(.close(name: name, end))
                    position = link.end
                    continue
                }
                plain.formUnion(["[", "]"])
            case "*", "_", "~":
                let count = text[position...].prefix { $0 == character }.count
                if let end = emphasisEnd(in: text, at: position, count: count) {
                    flush()
                    let mark = String(repeating: character, count: count)
                    items.append(.open(name: "\(mark)\(position)", [.markup(mark)]))
                    items += self.items(in: Array(text[position + count..<end]), plain: &plain, into: &builder)
                    items.append(.close(name: "\(mark)\(position)", mark))
                    position = end + count
                    continue
                }
                plain.insert(character)
                words += String(repeating: character, count: count)
                position += count
                continue
            case "<", "{", "&":
                if character == "<", let address = String(text[position...].prefix(2000)).prefixMatch(of: /<(?:[A-Za-z][A-Za-z0-9+.\-]+:[^\s<>]*|[^\s<>@]+@[^\s<>]+)>/)?.output {
                    flush()
                    items.append(.whole([.markup(String(address))], label: String(address.dropFirst().dropLast())))
                    position += address.count
                    continue
                }
                if let item = MarkupReader.inlineItem(in: text, at: &position, hasExpressions: hasExpressions, into: &builder) {
                    flush()
                    items.append(item)
                    continue
                }
                plain.insert(character)
            case "h", "H", "w", "W":
                let isStart = position == 0 || !(text[position - 1].isLetter || text[position - 1].isNumber)
                if isStart, let address = String(text[position...].prefix(2000)).prefixMatch(of: /(?i:https?:\/\/|www\.)[^\s<]*[^\s<?!.,:*_~'")\]]/)?.output {
                    flush()
                    items.append(.whole([.markup(String(address))], label: String(address)))
                    position += address.count
                    continue
                }
            default: break
            }
            words.append(character)
            position += 1
        }
        flush()
        return items
    }

    /// Where a run of exactly `count` of `mark` starts.
    private static func run(of mark: Character, count: Int, in text: [Character], from start: Int) -> Int? {
        var position = start
        while position < text.count {
            let length = text[position...].prefix { $0 == mark }.count
            if length == count { return position }
            position += max(length, 1)
        }
        return nil
    }

    private func emphasisEnd(in text: [Character], at start: Int, count: Int) -> Int? {
        let mark = text[start]
        func isWord(_ index: Int) -> Bool { text.indices.contains(index) && (text[index].isLetter || text[index].isNumber) }
        func isSpace(_ index: Int) -> Bool { !text.indices.contains(index) || text[index].isWhitespace }
        guard count <= (mark == "~" ? 2 : 3), !isSpace(start + count), !(mark == "_" && isWord(start - 1)) else { return nil }
        var position = start + count
        while position < text.count {
            switch text[position] {
            case "\\": position += 2
            case "`":
                let length = text[position...].prefix { $0 == "`" }.count
                position = Self.run(of: "`", count: length, in: text, from: position + length).map { $0 + length } ?? position + length
            case "[": position = link(in: text, at: position)?.end ?? position + 1
            case mark:
                let length = text[position...].prefix { $0 == mark }.count
                if length == count, !isSpace(position - 1), !(mark == "_" && isWord(position + count)) { return position }
                position += length
            default: position += 1
            }
        }
        return nil
    }

    /// The link or image whose `[` is at `start`: where its text ends, and where all of it ends.
    private func link(in text: [Character], at start: Int) -> (textEnd: Int, end: Int, needsText: Bool)? {
        var depth = 0
        var textEnd = start
        scan: while true {
            guard textEnd < text.count else { return nil }
            switch text[textEnd] {
            case "\\": textEnd += 1
            case "[": depth += 1
            case "]":
                depth -= 1
                if depth == 0 { break scan }
            default: break
            }
            textEnd += 1
        }
        let next = textEnd + 1
        if next < text.count, text[next] == "(" {
            var depth = 0
            var quote: Character?
            for position in next..<text.count {
                let character = text[position]
                if let open = quote {
                    if character == open, text[position - 1] != "\\" { quote = nil }
                } else if character == "\"" || character == "'", text[position - 1].isWhitespace {
                    quote = character
                } else if character == "(" {
                    depth += 1
                } else if character == ")" {
                    depth -= 1
                    if depth == 0 { return (textEnd, position + 1, false) }
                }
            }
        }
        let words = Self.reference(String(text[start + 1..<textEnd]))
        if next < text.count, text[next] == "[", let end = text[next...].firstIndex(of: "]") {
            let name = Self.reference(String(text[next + 1..<end]))
            if definitions.contains(name.isEmpty ? words : name) { return (textEnd, end + 1, name.isEmpty) }
        }
        return definitions.contains(words) ? (textEnd, next, true) : nil
    }
}

// MARK: - A page's file

extension PageText {
    /// The kinds of file whose text can be read.
    public static func canRead(file: String) -> Bool { ["astro", "md", "mdx", "markdown"].contains(fileExtension(file)) }

    private static func fileExtension(_ file: String) -> String { (file as NSString).pathExtension.lowercased() }

    /// The front matter keys that a visitor reads.
    private static let frontmatterKeys = [
        "title", "name", "description", "summary", "excerpt", "subtitle", "tagline", "imageAlt", "alt", "caption", "section", "role",
        // What the site's accounts on other networks say about the page.
        "posseText", "socialText",
    ]
    /// The ones that are a setting, or a name that is the same in each language.
    private static let settingKeys: Set<String> = [
        "lang", "slug", "id", "layout", "author", "audience", "posse", "syndicateTo", "syndicate-to", "syndication", "rsvp",
    ]

    /// Whether the value of `key` has words that a visitor can read, in a form that a draft doesn't have.
    private static func leavesText(in value: FrontmatterValue, of key: String) -> Bool {
        guard !settingKeys.contains(key), !key.lowercased().contains("date") else { return false }
        func isText(_ text: String) -> Bool {
            PageTextBuilder.isReadable(text) && text.wholeMatch(of: /\.{0,2}\/.*|\S*\.[A-Za-z0-9]{2,5}/) == nil
        }
        return switch value {
        // One word in lower case is a choice from a list, such as `interested`.
        case .string(let text): isText(text) && (text.contains(" ") || text.first?.isUppercase == true)
        case .array(let texts): texts.contains(where: isText)
        case .objectArray: true
        case .bool, .number, .date: false
        }
    }

    /// Reads the text of a page.
    ///
    /// - Parameters:
    ///   - contents: The page's file, with `\n` line breaks.
    ///   - file: Its path, for the kind of file.
    init(contents: String, file: String) {
        var builder = PageTextBuilder()
        let body = Frontmatter.body(contents)
        let isAstro = Self.fileExtension(file) == "astro"
        if !isAstro {
            let frontmatter = FrontmatterDocument.parse(contents)
            for key in Self.frontmatterKeys where frontmatter.isReadInFull(key) {
                if case .string(let text)? = frontmatter.value(for: key) { _ = builder.passage(text, .frontmatter(key: key)) }
            }
            for key in frontmatter.keys {
                guard let value = frontmatter.value(for: key) else { continue }
                let isPassage = Self.frontmatterKeys.contains(key) && frontmatter.isReadInFull(key)
                if !isPassage, Self.leavesText(in: value, of: key) { builder.textStays(inKey: key) }
            }
        } else if Self.codeHasText(String(contents.dropLast(body.count))) {
            builder.textIsInCode()
        }
        builder.add([.head(String(contents.dropLast(body.count)))])
        if isAstro {
            var reader = MarkupReader(body, hasExpressions: true)
            reader.read(into: &builder)
        } else {
            var reader = MarkdownReader(body, hasExpressions: Self.fileExtension(file) == "mdx")
            reader.read(into: &builder)
        }
        self = builder.page
    }

    /// The page's file with each passage replaced, or `nil` when a translation doesn't fit.
    func file(_ translations: [String]) -> String? {
        guard let page = render(translations) else { return nil }
        let values = zip(passages, translations).compactMap { passage, text -> (String, String)? in
            if case .frontmatter(let key) = passage.encoding { (key, text) } else { nil }
        }
        guard !values.isEmpty else { return page }
        var document = FrontmatterDocument.parse(page)
        for (key, text) in values { document.set(.string(text), for: key) }
        return document.serialized()
    }
}
