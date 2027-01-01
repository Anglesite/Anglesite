import Foundation

extension MergeReader {
    /// A style sheet: each rule is a part that holds its declarations, and each declaration has the
    /// name of its property. So two people can change two colors of one palette.
    static func styleSheet(_ text: String) -> MergeNode? {
        var cursor = Cursor(text)
        let open = cursor.takeSpace()
        guard let (children, close) = styleParts(&cursor, depth: 0), cursor.isAtEnd else { return nil }
        return MergeNode(open: open, children: children, close: close, rule: .style)
    }

    /// The rules and declarations up to the `}` that ends the block, or to the end of the text.
    private static func styleParts(_ cursor: inout Cursor, depth: Int) -> (parts: [MergeNode], tail: String)? {
        guard depth < maximumDepth else { return nil }
        var parts: [MergeNode] = []
        while true {
            if cursor.isAtEnd || cursor.current == UInt8(ascii: "}") { break }
            guard let part = stylePart(&cursor, depth: depth) else { return nil }
            parts.append(part)
            let start = cursor.index
            _ = cursor.takeSpace()
            if part.kind == .declaration {
                while cursor.current == UInt8(ascii: ";") {
                    cursor.index += 1
                    _ = cursor.takeSpace()
                }
            }
            parts[parts.count - 1].gap = cursor.text(from: start)
        }
        guard !parts.isEmpty else { return ([], "") }
        let tail = parts[parts.count - 1].gap
        parts[parts.count - 1].gap = ""
        return (MergeNode.numberingKeys(parts), tail)
    }

    /// One comment, rule or declaration.
    private static func stylePart(_ cursor: inout Cursor, depth: Int) -> MergeNode? {
        let start = cursor.index
        if cursor.starts(with: "/*") {
            return cursor.skip(past: "*/") ? MergeNode(cursor.text(from: start)) : nil
        }
        var brackets = 0
        while let byte = cursor.current {
            switch byte {
            case UInt8(ascii: "\\"):
                cursor.index += 2
                continue
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                guard cursor.skipQuoted(oneLine: true) else { return nil }
                continue
            case UInt8(ascii: "/") where cursor.byte(at: 1) == UInt8(ascii: "*"):
                guard cursor.skip(past: "*/") else { return nil }
                continue
            case UInt8(ascii: "("), UInt8(ascii: "["):
                brackets += 1
            case UInt8(ascii: ")"), UInt8(ascii: "]"):
                brackets -= 1
            case UInt8(ascii: "{") where brackets == 0:
                let prelude = cursor.text(from: start).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                cursor.index += 1
                _ = cursor.takeSpace()
                let open = cursor.text(from: start)
                guard let (parts, tail) = styleParts(&cursor, depth: depth + 1), cursor.current == UInt8(ascii: "}") else { return nil }
                cursor.index += 1
                return MergeNode(open: open, children: parts, close: tail + "}", rule: .style, key: prelude)
            case UInt8(ascii: ";") where brackets == 0, UInt8(ascii: "}") where brackets == 0:
                return declaration(cursor.text(from: start), &cursor)
            default:
                break
            }
            cursor.index += 1
        }
        cursor.index = cursor.end
        return brackets == 0 ? declaration(cursor.text(from: start), &cursor) : nil
    }

    /// - Parameter text: The declaration, possibly with the spaces before a `}`. Those are given back.
    private static func declaration(_ text: String, _ cursor: inout Cursor) -> MergeNode {
        var count = text.utf8.count
        for byte in text.utf8.reversed() {
            guard Cursor.isSpace(byte) else { break }
            count -= 1
        }
        cursor.index -= text.utf8.count - count
        let trimmed = String(text.utf8.prefix(count)) ?? text
        // `@import` and the like have no name. Two of them are two parts.
        let name = trimmed.hasPrefix("@") ? nil : trimmed.firstIndex(of: ":").map { trimmed[..<$0].trimmingCharacters(in: .whitespaces) }
        return MergeNode(trimmed, key: name, kind: .declaration)
    }
}
