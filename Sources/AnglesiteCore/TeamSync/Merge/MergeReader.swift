import Foundation

/// Reads a file into the parts that the merge works with. Each kind of file has an extension of
/// this type with its own reader.
///
/// A reader returns `nil` for text that it doesn't understand. The file is then merged by lines, so
/// a mistake in a file never stops the merge.
enum MergeReader {
    /// A place in the UTF-8 of a text. Every character that the readers look for is ASCII, so bytes
    /// are enough, and they are much faster than `Character`.
    struct Cursor {
        let bytes: [UInt8]
        var index = 0
        let end: Int

        init(_ text: some StringProtocol) {
            bytes = Array(text.utf8)
            end = bytes.count
        }

        var isAtEnd: Bool { index >= end }
        var current: UInt8? { index < end ? bytes[index] : nil }

        func byte(at offset: Int) -> UInt8? {
            index + offset < end ? bytes[index + offset] : nil
        }

        func starts(with text: StaticString) -> Bool {
            text.withUTF8Buffer { bytes[index..<end].starts(with: $0) }
        }

        func text(from start: Int, to end: Int? = nil) -> String {
            String(decoding: bytes[start..<(end ?? index)], as: UTF8.self)
        }

        /// Goes past spaces and line ends, and returns them.
        mutating func takeSpace() -> String {
            let start = index
            while let byte = current, Self.isSpace(byte) { index += 1 }
            return text(from: start)
        }

        /// Goes past the next `text`; stays where it is and returns `false` when there is none.
        mutating func skip(past text: StaticString) -> Bool {
            let count = text.utf8CodeUnitCount
            var place = index
            while place + count <= end {
                if text.withUTF8Buffer({ bytes[place..<(place + count)].elementsEqual($0) }) {
                    index = place + count
                    return true
                }
                place += 1
            }
            return false
        }

        /// Goes past a quoted text that starts here. A `\` before a character takes away its meaning.
        mutating func skipQuoted(oneLine: Bool = false) -> Bool {
            guard let quote = current else { return false }
            var place = index + 1
            while place < end {
                if bytes[place] == UInt8(ascii: "\\") {
                    place += 2
                    continue
                }
                if oneLine, bytes[place] == UInt8(ascii: "\n") { return false }
                if bytes[place] == quote {
                    index = place + 1
                    return true
                }
                place += 1
            }
            return false
        }

        static func isSpace(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t")
                || byte == UInt8(ascii: "\r") || byte == 0x0C
        }
    }

    /// How deep the readers go. Deeper text is kept as one part.
    static let maximumDepth = 64

    // MARK: Lines

    /// The lines of `text` as parts, without a check of what they say.
    static func lines(_ text: some StringProtocol) -> [MergeNode] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return zip(lines.indices, lines).map { index, line in
            MergeNode(
                String(line), kind: isImport(line) ? .importLine : .plain, gap: index == lines.count - 1 ? "" : "\n")
        }
    }

    /// A file that is read line by line.
    static func lineFile(_ text: String) -> MergeNode {
        let body = text.hasSuffix("\n") ? text.dropLast() : text[...]
        return MergeNode(open: "", children: text.isEmpty ? [] : lines(body), close: body.endIndex == text.endIndex ? "" : "\n", rule: .lines)
    }

    /// Whether `line` is a complete `import`.
    static func isImport(_ line: some StringProtocol) -> Bool {
        guard line.hasPrefix("import "), let last = line.trimmingCharacters(in: CharacterSet(charactersIn: " ;")).last else { return false }
        return last == "\"" || last == "'"
    }

    // MARK: Settings

    /// A file of `KEY=value` lines, such as `.site-config`.
    static func settings(_ text: String) -> MergeNode {
        fieldGroup(open: "", text: text, close: "") { line in
            line.hasPrefix("#") ? nil : line.firstIndex(of: "=").map { line[..<$0].trimmingCharacters(in: .whitespaces) }
        }
    }

    /// The fields between the two `---` lines of a page or post.
    static func frontMatter(open: String, text: String, close: String) -> MergeNode {
        fieldGroup(open: open, text: text, close: close, continues: { line in
            // A value over several lines: the next ones are indented, are items of a list, or close one.
            [" ", "\t", "- ", "]", "}"].contains { line.hasPrefix($0) } || line == "-"
        }) { line in
            line.hasPrefix("#") ? nil : Frontmatter.splitKeyValue(line)?.key
        }
    }

    private static func fieldGroup(
        open: String, text: String, close: String, continues: (String) -> Bool = { _ in false }, key: (String) -> String?
    ) -> MergeNode {
        var nodes: [MergeNode] = []
        var start = open
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.allSatisfy(\.isWhitespace) {
                // An empty line belongs to what is around it.
                if nodes.isEmpty { start += line + "\n" } else { nodes[nodes.count - 1].gap += line + "\n" }
                continue
            }
            if continues(line), let last = nodes.last, last.key != nil {
                nodes[nodes.count - 1] = MergeNode(last.text + last.gap + line, key: last.key, gap: "\n")
            } else {
                nodes.append(MergeNode(line, key: key(line), gap: "\n"))
            }
        }
        // The last line end was added to a line that had none.
        if nodes.isEmpty {
            return MergeNode(open: open + text, children: [], close: close, rule: .fields)
        }
        let tail = nodes[nodes.count - 1].gap.dropLast()
        nodes[nodes.count - 1].gap = ""
        return MergeNode(open: start, children: MergeNode.numberingKeys(nodes), close: tail + close, rule: .fields)
    }
}
