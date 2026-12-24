import Foundation

/// The small part of TypeScript that ``FrontmatterSchemaReader`` needs to read a site's content
/// config: where a constant's value starts and ends, what an object literal holds, and which calls
/// a chain makes. It never runs the file and it isn't a parser — a construct it doesn't know
/// yields `nil`, so the caller leaves it out rather than guessing.
///
/// Positions are offsets into `raw`. `code` has the same length with every comment blanked and the
/// text inside every string and regular expression replaced by a filler, so a bracket or a comma in
/// a comment, a glob pattern (`'**/*.md'`) or a description can't be taken for structure.
struct TypeScriptSource {
    let raw: [Unicode.Scalar]
    let code: [Unicode.Scalar]

    /// One entry of an object literal.
    enum Member: Equatable {
        case property(key: String, value: Range<Int>)
        /// `{ projects }`: the key and the constant share a name.
        case shorthand(String)
        /// `...shared`: the range is what is spread.
        case spread(Range<Int>)
        /// A method, a computed key, or anything else that has no value to read.
        case unreadable
    }

    /// One step of a call chain: `coerce`, or `date` with the range between its parentheses.
    struct Call: Equatable {
        let name: String
        let arguments: Range<Int>?
    }

    private static let filler: Unicode.Scalar = "\u{1}"

    init(_ text: String) {
        raw = Array(text.unicodeScalars)
        code = Self.masked(raw)
    }

    var all: Range<Int> { 0..<code.count }

    // MARK: Constants and imports

    /// The value of `const NAME = …` (also `let`/`var`, exported or not), or `nil` when the file
    /// has no such constant.
    func constant(_ name: String) -> Range<Int>? {
        constants().first { $0.name == name }?.value
    }

    /// Every `const NAME = …` in the file, in order.
    func constants() -> [(name: String, value: Range<Int>)] {
        var found: [(name: String, value: Range<Int>)] = []
        var index = 0
        while index < code.count {
            guard let word = identifier(at: index) else { index += 1; continue }
            index += word.unicodeScalars.count
            guard ["const", "let", "var"].contains(word) else { continue }
            let nameStart = skipSpace(from: index)
            guard let name = identifier(at: nameStart) else { continue }
            var cursor = skipSpace(from: nameStart + name.unicodeScalars.count)
            if cursor < code.count, code[cursor] == ":" {
                // A type annotation: the value starts after the next `=` that isn't an arrow.
                while cursor < code.count, code[cursor] != ";",
                      code[cursor] != "=" || (cursor + 1 < code.count && code[cursor + 1] == ">") {
                    cursor += code[cursor] == "=" ? 2 : 1
                }
            }
            guard cursor < code.count, code[cursor] == "=" else { continue }
            let value = expression(from: cursor + 1)
            found.append((name, value))
            index = value.upperBound
        }
        return found
    }

    /// The module a named import (`import { NAME } from "module"`) brings `name` in from. A renamed
    /// import (`a as b`), a default import and a type import don't count.
    func module(importing name: String) -> String? {
        var index = 0
        while index < code.count {
            guard let word = identifier(at: index) else { index += 1; continue }
            index += word.unicodeScalars.count
            guard word == "import" else { continue }
            let open = skipSpace(from: index)
            guard open < code.count, code[open] == "{", let close = closing(open) else { continue }
            let names = split((open + 1)..<close).map { text($0) }
            let from = skipSpace(from: close + 1)
            guard identifier(at: from) == "from" else { continue }
            let quote = skipSpace(from: from + 4)
            guard let end = endOfString(at: quote) else { continue }
            if names.contains(name) { return string(quote..<end) }
            index = end
        }
        return nil
    }

    // MARK: Values

    /// The text of a string literal, or `nil` for anything else, a template with `${…}` included.
    func string(_ range: Range<Int>) -> String? {
        let range = trimmed(range)
        guard let end = endOfString(at: range.lowerBound), end == range.upperBound else { return nil }
        var out = String.UnicodeScalarView()
        var index = range.lowerBound + 1
        while index < end - 1 {
            if raw[index] == "\\", index + 1 < end - 1 { index += 1 }
            if raw[index] == "$", raw[range.lowerBound] == "`", index + 1 < end, raw[index + 1] == "{" { return nil }
            out.append(raw[index])
            index += 1
        }
        return String(out)
    }

    /// The items of an array literal, or `nil` when `range` isn't one.
    func array(_ range: Range<Int>) -> [Range<Int>]? {
        let range = trimmed(range)
        guard let first = range.first, code[first] == "[", let close = closing(first) else { return nil }
        return split((first + 1)..<close)
    }

    /// The members of an object literal, or `nil` when `range` doesn't start with one. A suffix
    /// (`as const`, `satisfies …`) is ignored.
    func object(_ range: Range<Int>) -> [Member]? {
        let range = trimmed(range)
        guard let first = range.first, code[first] == "{", let close = closing(first) else { return nil }
        return split((first + 1)..<close).map(member)
    }

    /// The whole of `range` as one name, or `nil`.
    func name(_ range: Range<Int>) -> String? {
        let range = trimmed(range)
        guard let first = range.first, let name = identifier(at: first),
              name.unicodeScalars.count == range.count else { return nil }
        return name
    }

    /// `z.coerce.date().optional()` as its steps, or `nil` when `range` is anything but one chain
    /// of names and calls.
    func calls(_ range: Range<Int>) -> [Call]? {
        let range = trimmed(range)
        var steps: [Call] = []
        var index = range.lowerBound
        while index < range.upperBound {
            guard let name = identifier(at: index) else { return nil }
            index = skipSpace(from: index + name.unicodeScalars.count)
            var arguments: Range<Int>?
            if index < range.upperBound, code[index] == "(", let close = closing(index) {
                arguments = (index + 1)..<close
                index = skipSpace(from: close + 1)
            }
            steps.append(Call(name: name, arguments: arguments))
            guard index < range.upperBound else { break }
            if ["as", "satisfies"].contains(identifier(at: index)) { break }
            guard code[index] == "." else { return nil }
            index = skipSpace(from: index + 1)
        }
        return steps.isEmpty ? nil : steps
    }

    /// What an arrow function returns, for `({ image }) => z.object({…})` and for the same function
    /// with a block that returns it. Any other value comes back as it is.
    func returned(from range: Range<Int>) -> Range<Int> {
        let range = trimmed(range)
        guard let first = range.first else { return range }
        var index = first
        if code[first] == "(", let close = closing(first) {
            index = close + 1
        } else if let parameter = identifier(at: first) {
            index = first + parameter.unicodeScalars.count
        }
        index = skipSpace(from: index)
        guard index + 1 < range.upperBound, code[index] == "=", code[index + 1] == ">" else { return range }
        var body = trimmed((index + 2)..<range.upperBound)
        if let open = body.first, code[open] == "(", let close = closing(open), close == body.upperBound - 1 {
            body = trimmed((open + 1)..<close)
        }
        guard let open = body.first, code[open] == "{", let close = closing(open) else { return body }
        var cursor = open + 1
        while cursor < close {
            if let word = identifier(at: cursor) {
                cursor += word.unicodeScalars.count
                if word == "return" { return expression(from: cursor, limit: close) }
            } else if "([{".unicodeScalars.contains(code[cursor]), let end = closing(cursor) {
                cursor = end + 1
            } else {
                cursor += 1
            }
        }
        return body
    }

    func text(_ range: Range<Int>) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: raw[range])
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Scanning

    private func member(_ range: Range<Int>) -> Member {
        let start = range.lowerBound
        if range.count > 3, code[start] == ".", code[start + 1] == ".", code[start + 2] == "." {
            return .spread(trimmed((start + 3)..<range.upperBound))
        }
        let key: String
        var index: Int
        if let end = endOfString(at: start), let quoted = string(start..<end) {
            (key, index) = (quoted, end)
        } else if let plain = identifier(at: start) {
            (key, index) = (plain, start + plain.unicodeScalars.count)
            if index == range.upperBound { return .shorthand(key) }
        } else {
            return .unreadable
        }
        index = skipSpace(from: index)
        guard index < range.upperBound, code[index] == ":" else { return .unreadable }
        return .property(key: key, value: trimmed((index + 1)..<range.upperBound))
    }

    /// From `start` to the end of the expression there: a `;`, a comma or closing bracket of what
    /// surrounds it, or a line break that the next line doesn't continue.
    private func expression(from start: Int, limit: Int? = nil) -> Range<Int> {
        let limit = limit ?? code.count
        let start = min(skipSpace(from: start), limit)
        var index = start
        var last: Unicode.Scalar = "="
        while index < limit {
            let scalar = code[index]
            if "([{".unicodeScalars.contains(scalar) {
                guard let close = closing(index), close < limit else { return start..<limit }
                last = code[close]
                index = close + 1
                continue
            }
            if ";,)]}".unicodeScalars.contains(scalar) { break }
            if scalar == "\n" {
                let next = skipSpace(from: index)
                let continues = next < limit
                    && (".?:&|+=".unicodeScalars.contains(code[next]) || "=>?:&|+.(,".unicodeScalars.contains(last))
                guard continues else { break }
                index = next
                continue
            }
            if !Self.isSpace(scalar) { last = scalar }
            index += 1
        }
        return trimmed(start..<index)
    }

    /// The items between top-level commas, each trimmed, with empty ones (a trailing comma) dropped.
    private func split(_ range: Range<Int>) -> [Range<Int>] {
        var parts: [Range<Int>] = []
        var start = range.lowerBound
        var index = start
        while index < range.upperBound {
            if "([{".unicodeScalars.contains(code[index]), let close = closing(index) {
                index = close + 1
                continue
            }
            if code[index] == "," {
                parts.append(trimmed(start..<index))
                start = index + 1
            }
            index += 1
        }
        parts.append(trimmed(start..<range.upperBound))
        return parts.filter { !$0.isEmpty }
    }

    /// The bracket that closes the one at `open`, or `nil` when the file never closes it.
    private func closing(_ open: Int) -> Int? {
        var depth = 0
        for index in open..<code.count {
            switch code[index] {
            case "(", "[", "{": depth += 1
            case ")", "]", "}":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }

    /// The name that starts at `index`, or `nil` there or in the middle of one.
    private func identifier(at index: Int) -> String? {
        guard index < code.count, Self.isWord(code[index]), !("0"..."9").contains(code[index]),
              index == 0 || !Self.isWord(code[index - 1]) else { return nil }
        var name = String.UnicodeScalarView()
        for scalar in code[index...] {
            guard Self.isWord(scalar) else { break }
            name.append(scalar)
        }
        return String(name)
    }

    /// Just past the string literal that starts at `index`, or `nil` when none does.
    private func endOfString(at index: Int) -> Int? {
        guard index < code.count, "'\"`".unicodeScalars.contains(code[index]) else { return nil }
        var end = index + 1
        while end < code.count, code[end] == Self.filler { end += 1 }
        return end < code.count && code[end] == code[index] ? end + 1 : nil
    }

    private func skipSpace(from index: Int) -> Int {
        var index = index
        while index < code.count, Self.isSpace(code[index]) { index += 1 }
        return index
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        var (lower, upper) = (range.lowerBound, range.upperBound)
        while lower < upper, Self.isSpace(code[lower]) { lower += 1 }
        while upper > lower, Self.isSpace(code[upper - 1]) { upper -= 1 }
        return lower..<upper
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isWhitespace }

    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || scalar == "$" || scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
    }

    private static func masked(_ raw: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var code = raw
        var index = 0
        var last: Unicode.Scalar = "="
        /// Blanks up to the unescaped `end` and returns the position after it.
        func maskLiteral(from start: Int, to end: Unicode.Scalar, multiline: Bool) -> Int {
            var cursor = start
            var inClass = false
            while cursor < raw.count {
                let scalar = raw[cursor]
                if scalar == "\n", !multiline { return cursor }
                if scalar == "\\", cursor + 1 < raw.count {
                    code[cursor] = filler
                    code[cursor + 1] = filler
                    cursor += 2
                    continue
                }
                if end == "/" { inClass = scalar == "[" || (inClass && scalar != "]") }
                if scalar == end, !inClass { return cursor + 1 }
                code[cursor] = filler
                cursor += 1
            }
            return cursor
        }
        while index < raw.count {
            let scalar = raw[index]
            let next = index + 1 < raw.count ? raw[index + 1] : " "
            if scalar == "/", next == "/" {
                while index < raw.count, raw[index] != "\n" { code[index] = " "; index += 1 }
                continue
            }
            if scalar == "/", next == "*" {
                var end = index + 2
                while end < raw.count, !(raw[end] == "/" && raw[end - 1] == "*" && end > index + 2) { end += 1 }
                for position in index..<min(end + 1, raw.count) where raw[position] != "\n" { code[position] = " " }
                index = end + 1
                continue
            }
            if "'\"`".unicodeScalars.contains(scalar) {
                index = maskLiteral(from: index + 1, to: scalar, multiline: scalar == "`")
                last = scalar
                continue
            }
            // A slash where a value can start is a regular expression, not a division.
            if scalar == "/", "(,=:[!&|?{};>".unicodeScalars.contains(last) {
                code[index] = filler
                let end = maskLiteral(from: index + 1, to: "/", multiline: false)
                if end <= raw.count, raw[end - 1] == "/" { code[end - 1] = filler }
                index = end
                last = filler
                continue
            }
            if !isSpace(scalar) { last = scalar }
            index += 1
        }
        return code
    }
}
