import Foundation

extension MergeReader {
    /// A post or page in Markdown, Markdoc or MDX: the fields between the `---` lines one by one,
    /// then each heading, paragraph, list item and other block.
    static func markdown(_ text: String) -> MergeNode {
        let (front, body) = split(text)
        let page = markdownBody(body)
        guard let front else { return page }
        let fields = front.text.map { frontMatter(open: front.open, text: $0, close: front.close) }
            ?? MergeNode(open: front.open, children: [], close: front.close, rule: .fields)
        guard case .group(let open, let children, let close, let rule) = fields.content else { return page }
        return joined(MergeNode(open: open, children: children, close: close, rule: rule, key: frontMatterKey), with: page)
    }

    static func markdownBody(_ text: Substring) -> MergeNode {
        var reader = MarkdownBlocks()
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) { reader.add(String(line)) }
        return reader.finish()
    }
}

/// Divides Markdown into blocks, line by line. It needs to know only where a block ends, and for a
/// form that it doesn't know that is an empty line.
private struct MarkdownBlocks {
    private enum State: Equatable {
        case none
        case paragraph
        /// Ends at a line with the same characters, as many or more.
        case fence(character: Character, count: Int)
        /// The next lines belong to it when they have this many spaces before them.
        case listItem(indent: Int)
        /// An `import` over several lines, in MDX.
        case code
    }

    private var open = ""
    private var nodes: [MergeNode] = []
    private var state = State.none
    private var lastLineWasEmpty = false

    mutating func add(_ line: String) {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let words = line.trimmingCharacters(in: .whitespaces)
        defer { lastLineWasEmpty = words.isEmpty }

        if case .fence(let character, let count) = state {
            extend(line)
            if words.count >= count, words.allSatisfy({ $0 == character }) { state = .none }
            return
        }
        if words.isEmpty {
            if nodes.isEmpty { open += line + "\n" } else { nodes[nodes.count - 1].gap += line + "\n" }
            if state == .paragraph { state = .none }
            return
        }
        if state == .code {
            extend(line)
            if MergeReader.isImport("import " + words) { state = .none }
            return
        }
        if case .listItem(let needed) = state {
            // A line of the item's own text can also start at the margin, directly after the item.
            if indent >= needed || (!lastLineWasEmpty && !startsBlock(words, indent: indent)) { return extend(line) }
        }

        if let fence = fence(words) {
            start(line, .fence(character: fence.character, count: fence.count))
        } else if let itemIndent = listItem(words, indent: indent), !(state == .paragraph && isNumberInText(words)) {
            start(line, .listItem(indent: itemIndent), kind: .listItem)
        } else if words.hasPrefix("import "), state == .none {
            let isComplete = MergeReader.isImport(words)
            start(line, isComplete ? .none : .code, key: isComplete ? words : nil, kind: .importLine)
        } else if isHeading(words) || isRule(words) && state != .paragraph {
            start(line, .none)
        } else if state == .paragraph {
            extend(line)
        } else {
            start(line, .paragraph)
        }
    }

    mutating func finish() -> MergeNode {
        // The last line end was added to a line that had none.
        guard !nodes.isEmpty else {
            return MergeNode(open: String(open.dropLast()), children: [], close: "", rule: .markdown)
        }
        let close = String(nodes[nodes.count - 1].gap.dropLast())
        nodes[nodes.count - 1].gap = ""
        return MergeNode(open: open, children: MergeNode.numberingKeys(nodes), close: close, rule: .markdown)
    }

    private mutating func start(_ line: String, _ state: State, key: String? = nil, kind: MergeNode.Kind = .plain) {
        nodes.append(MergeNode(line, key: key, kind: kind, gap: "\n"))
        self.state = state
    }

    private mutating func extend(_ line: String) {
        let last = nodes[nodes.count - 1]
        nodes[nodes.count - 1] = MergeNode(last.text + last.gap + line, key: last.key, kind: last.kind, gap: "\n")
    }

    private func startsBlock(_ words: String, indent: Int) -> Bool {
        fence(words) != nil || listItem(words, indent: indent) != nil || isHeading(words) || isRule(words)
    }

    private func fence(_ words: String) -> (character: Character, count: Int)? {
        guard let first = words.first, first == "`" || first == "~" || first == "$" else { return nil }
        let count = words.prefix { $0 == first }.count
        if first == "$" { return count == 2 && words.count == 2 ? (first, count) : nil }
        // Text in backquotes at the start of a paragraph isn't a fence.
        return count >= 3 && !(first == "`" && words.dropFirst(count).contains("`")) ? (first, count) : nil
    }

    private func isHeading(_ words: String) -> Bool {
        let level = words.prefix { $0 == "#" }.count
        return (1...6).contains(level) && (words.count == level || words.dropFirst(level).first == " ")
    }

    private func isRule(_ words: String) -> Bool {
        guard let first = words.first, "-*_".contains(first) else { return false }
        let marks = words.filter { $0 != " " }
        return marks.count >= 3 && marks.allSatisfy { $0 == first }
    }

    /// How many spaces the next lines of a list item that starts here need; `nil` for another line.
    private func listItem(_ words: String, indent: Int) -> Int? {
        guard !isRule(words) else { return nil }
        var marker = 1
        if let first = words.first, "-*+".contains(first) {
        } else {
            let digits = words.prefix { ("0"..."9").contains($0) }.count
            guard (1...9).contains(digits), let end = words.dropFirst(digits).first, end == "." || end == ")" else { return nil }
            marker = digits + 1
        }
        guard words.count == marker || words.dropFirst(marker).first == " " else { return nil }
        return indent + marker + 1
    }

    /// Whether a line in a paragraph starts with a number that isn't a list's, as in "in\n2019. It".
    private func isNumberInText(_ words: String) -> Bool {
        words.first?.isNumber == true && !words.hasPrefix("1.") && !words.hasPrefix("1)")
    }
}
