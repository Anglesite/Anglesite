import Foundation

/// A parsed frontmatter scalar/array value. Mirrors the `string | boolean | string[]` union the
/// Node `parseFrontmatter` returns — the distinction matters to the scanner (`draft === true`
/// wants a real boolean; `Array.isArray(tags)` wants a real array).
///
/// `.number` and `.date` are write-only cases: `Frontmatter.parse` never produces them (a numeric
/// or date scalar parses as `.string`), but the editor uses them via `FrontmatterDocument.set` so
/// those fields serialize **unquoted** — `rating: 4` (not `rating: "4"`) and
/// `publishDate: 2026-01-01T00:00:00.000Z` (not `…: "…"`). Quoting would make YAML read the value
/// as a string and fail a content collection's `z.number()`/non-coercing date schema. `.date`
/// carries an already-formatted scalar (the editor decides date-only vs. full ISO by field kind),
/// emitted verbatim, matching `ContentScaffold`'s unquoted dates.
public enum FrontmatterValue: Equatable, Sendable {
    /// A textual scalar — also what numeric and date scalars parse as (see the type note),
    /// since ``Frontmatter/parse(_:)`` never guesses at types it wasn't asked to distinguish.
    case string(String)
    /// A real YAML boolean (`true`/`false` unquoted) — kept distinct so scanner checks like
    /// `draft == true` can't be satisfied by the string `"true"`.
    case bool(Bool)
    /// A string array from either inline (`[a, b]`) or block (`- a`) form.
    case array([String])
    /// Write-only numeric scalar (see the type note): never produced by ``Frontmatter/parse(_:)``,
    /// but serialized **unquoted** by the editor so `z.number()` collection schemas still validate.
    case number(Double)
    /// A preformatted date scalar emitted **unquoted**. `s` must be a safe bare YAML scalar — no
    /// newlines, no `: ` (colon-space) sequences — because `FrontmatterDocument.render` emits it
    /// verbatim, unescaped. It is always produced by `TypedContentEditor.format()`
    /// (`ISO8601DateFormatter` output or its 10-char date-only prefix), which satisfies that.
    case date(String)
    /// A repeating group of small structured records — e.g. h-resume `experience` entries. Each
    /// inner `[FrontmatterRecordField]` is one record's fields in declared order; the outer array
    /// is the ordered list of records. Record field values are conventionally scalar (`.string`,
    /// `.bool`, `.number`, `.date`) — never `.array`/`.objectArray` — matching
    /// `ContentTypeField.Kind.objectArray`'s member-field restriction; nothing in this codebase
    /// constructs a nested shape, so `FrontmatterDocument.render`'s scalar renderer treats one as
    /// an empty fallback rather than recursing.
    case objectArray([[FrontmatterRecordField]])
}

/// One name/value pair inside a `FrontmatterValue.objectArray` record, in declaration order.
public struct FrontmatterRecordField: Equatable, Sendable {
    /// The field's YAML key within its record.
    public let name: String
    /// The field's value — conventionally scalar (see ``FrontmatterValue/objectArray(_:)``'s
    /// nesting restriction).
    public let value: FrontmatterValue
    /// Creates a record field. Unlabeled parameters keep literal record construction
    /// readable — these appear in bulk when building `objectArray` values.
    public init(_ name: String, _ value: FrontmatterValue) {
        self.name = name
        self.value = value
    }
}

/// Native port of `server/content-frontmatter.mjs` (Bucket 1, #275).
///
/// A deliberately minimal YAML reader for the handful of fields `list_content` needs off
/// article-like collection entries (`title`, `slug`, `draft`, `publishDate`, `date`, `tags`).
/// It parses exactly that subset — quoted/unquoted scalars, booleans, and string arrays in both
/// inline (`[a, b]`) and block (`- a`) form, top-level keys only — and leaves anything it doesn't
/// recognize out of the returned map rather than guessing.
public enum Frontmatter {
    /// Parse the leading `---` frontmatter block of `source`. Returns an empty map when there is
    /// no frontmatter at the start of the file. As in Astro, blank lines can come before it (#2811).
    public static func parse(_ source: String) -> [String: FrontmatterValue] {
        guard let block = frontmatterBlock(source) else { return [:] }

        var out: [String: FrontmatterValue] = [:]
        // Split on `\n` and `\r\n` (the Node parser's `/\r?\n/`) by normalizing CRLF first.
        let lines = block.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            defer { i += 1 }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            // Only top-level keys (no leading whitespace) start a new field.
            if let first = line.first, first == " " || first == "\t" { continue }

            guard let (key, text) = splitKeyValue(line) else { continue }
            let rawValue = withoutComment(text)

            // A value that goes on over the next lines (`title: >-`) is read whole, or left out when this
            // doesn't read its form.
            let continuation = continuation(of: rawValue, in: lines[(i + 1)...])
            if !continuation.isEmpty {
                i += continuation.count
                // A bare `key:` with a map under it stays an empty value.
                out[key] = value(rawValue, continuedBy: continuation)
                    ?? (rawValue.isEmpty ? onlyValue(in: continuation) ?? .string("") : nil)
                continue
            }

            if rawValue.isEmpty {
                // Possible block array on the following indented `- item` lines.
                var items: [String] = []
                var j = i + 1
                while j < lines.count, let item = blockArrayItem(lines[j]) {
                    items.append(unquote(withoutComment(item)))
                    j += 1
                }
                if !items.isEmpty {
                    out[key] = .array(items)
                    i = j - 1
                } else {
                    out[key] = .string("")
                }
                continue
            }

            out[key] = parseScalarOrArray(rawValue)
        }
        return out
    }

    /// Everything after the closing `---` fence — the raw markdown/astro body with the
    /// frontmatter block removed. Returns the whole input when there is no fence at the
    /// start or the fence is unterminated (malformed file — don't eat content). Companion to
    /// `parse`, added for the content-help chunker (Slice 6, #465).
    public static func body(_ source: String) -> String {
        guard let match = source.firstMatch(of: frontmatterPattern) else { return source }
        var rest = source[match.range.upperBound...]
        // Drop the closing fence's own line ending so the body starts on the next line.
        // "\r\n" is one `Character`.
        if rest.hasPrefix("\r\n") || rest.hasPrefix("\n") { rest = rest.dropFirst() }
        return String(rest)
    }

    // MARK: - Helpers

    /// A computed property, not `static let`: the literal's pattern is already compiled at build
    /// time, so re-evaluating it per access is cheap — and unlike a stored static property, a
    /// computed one doesn't need `Regex` (which isn't `Sendable`) to satisfy Swift 6's
    /// static-storage concurrency-safety check.
    ///
    /// `.matchingSemantics(.unicodeScalar)` matches `NSRegularExpression`'s original UTF-16-based
    /// behavior: Swift's default grapheme-cluster mode treats a `\r\n` sequence as a single
    /// `Character`, so `\r?` and `\n` — matched as separate quantified items — can never match a
    /// real CRLF fence without it.
    private static var frontmatterPattern: Regex<(Substring, Substring?)> {
        #/^(?:\u{FEFF}?|[\s\u{FEFF}]*\n)---[ \t]*\r?\n(?:([\s\S]*?)\r?\n)??---/#.matchingSemantics(.unicodeScalar)
    }

    /// Extract the text between the opening `---<newline>` and the first following `<newline>---`,
    /// with nothing but a byte order mark or blank lines before it. `nil` if there is no such block.
    private static func frontmatterBlock(_ source: String) -> String? {
        guard let match = source.firstMatch(of: frontmatterPattern) else { return nil }
        // An empty block has no line of its own: `---`, then `---`.
        return String(match.output.1 ?? "")
    }

    /// Split `key: value` where key is `[A-Za-z0-9_-]+`. Value is right-trimmed of surrounding
    /// whitespace (`\s*(.*)` in the Node regex, then `.trim()`). As in YAML, the key can have quotes
    /// around it (`"draft": true`) and spaces after it (`draft : true`) (#2811).
    static func splitKeyValue(_ line: String) -> (key: String, value: String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        var name = line[..<colon]
        while let last = name.last, last == " " || last == "\t" { name.removeLast() }
        if let quote = name.first, quote == "\"" || quote == "'", name.count > 1, name.last == quote {
            name = name.dropFirst().dropLast()
        }
        let key = String(name)
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
            return nil
        }
        let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        return (key, value)
    }

    /// Whether a line under a bare `key:` is a map's. YAML needs a space after the colon of a map, so
    /// `2026-07-08T10:00:00Z` and `https://example.com` are text.
    private static func isMapEntry(_ line: String) -> Bool {
        guard let value = splitKeyValue(line)?.value else { return false }
        return value.isEmpty || line.contains(": ") || line.contains(":\t")
    }

    /// A value without the comment after it. As in YAML, a comment starts at a `#` that is not in
    /// quotes and has a space before it.
    /// - Parameter text: The text after the key's colon, trimmed.
    static func withoutComment(_ text: String) -> String {
        let isList = text.hasPrefix("[") || text.hasPrefix("{")
        var quote: Character?
        var isEscaped = false
        // A quote opens only at the start of a value: in `It's` it is a character.
        var canOpen = true
        var isAfterSpace = true
        for index in text.indices {
            let character = text[index]
            let isSpace = character == " " || character == "\t"
            if let open = quote {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\", open == "\"" {
                    isEscaped = true
                } else if character == open {
                    quote = nil
                    // `''` in single quotes is an apostrophe, so the second one opens them again.
                    canOpen = character == "'"
                }
            } else if canOpen, character == "\"" || character == "'" {
                quote = character
                canOpen = false
            } else if character == "#", isAfterSpace {
                return text[..<index].trimmingCharacters(in: .whitespaces)
            } else if !isSpace {
                canOpen = isList && "[{,:".contains(character)
            }
            isAfterSpace = isSpace
        }
        return text
    }

    /// The value under a bare `key:` when only comments are with it, read as if it were on the key's
    /// own line. `nil` for more than one line, and for a map.
    ///
    /// `FrontmatterDocument` must not take such a value as read in full, because an edit would then
    /// remove the comments.
    static func onlyValue(in lines: ArraySlice<String>) -> FrontmatterValue? {
        let texts = lines.map { withoutComment($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
        guard texts.count == 1, !isMapEntry(texts[0]) else { return nil }
        return parseScalarOrArray(texts[0])
    }

    /// The lines after a `key: value` line that belong to its value: a block of text (`>-`, `|`),
    /// text or a `[list]` that goes on over several lines, or whatever a bare `key:` holds. Empty
    /// for a value on one line, and for a bare `key:` whose lines are a list, which the callers read.
    /// - Parameters:
    ///   - raw: The text after the key's colon, trimmed.
    ///   - lines: The lines after the key's own, to the end of the frontmatter.
    static func continuation(of raw: String, in lines: ArraySlice<String>) -> ArraySlice<String> {
        if raw.isEmpty, let first = lines.first(where: { !isBlankOrComment($0) }), blockArrayItem(first) != nil {
            return []
        }
        var run = lines.prefix { $0.allSatisfy(\.isWhitespace) || $0.first == " " || $0.first == "\t" }
        if raw.hasPrefix("["), let depth = openBrackets(raw), depth > 0 {
            // The closing bracket can be at the start of a line, where a key would be.
            var text = raw
            for (offset, line) in lines.enumerated() {
                text += "\n" + line
                if openBrackets(text) == 0 { run = lines.prefix(offset + 1); break }
            }
        }
        let isBlockText = raw.hasPrefix("|") || raw.hasPrefix(">")
        while let last = run.last, isBlockText ? last.allSatisfy(\.isWhitespace) : isBlankOrComment(last) {
            run.removeLast()
        }
        return run
    }

    /// The value of a key that goes on over `lines`, or `nil` when this doesn't read its form (a
    /// nested map, a comment inside the value): the value is then left as it is in the file.
    static func value(_ raw: String, continuedBy lines: ArraySlice<String>) -> FrontmatterValue? {
        if raw.hasPrefix("|") || raw.hasPrefix(">") { return blockText(raw, lines).map(FrontmatterValue.string) }
        let trimmed = ([raw] + lines).map { $0.trimmingCharacters(in: .whitespaces) }.drop(while: \.isEmpty)
        guard let first = trimmed.first, !trimmed.contains(where: { $0.hasPrefix("#") || $0.contains(" #") }),
              !["{", "&", "*", "!"].contains(where: first.hasPrefix) else { return nil }
        let text = folded(trimmed)
        if first.hasPrefix("[") {
            guard text.hasSuffix("]"), case .array(let items) = parseScalarOrArray(text) else { return nil }
            // A comma after the last item isn't one more item.
            return .array(items.last == "" ? items.dropLast() : items)
        }
        if let quote = first.first, quote == "\"" || quote == "'" {
            // A backslash at the end of a line joins it to the next one, which isn't read here.
            guard text.count > 1, text.last == quote, !trimmed.contains(where: { $0.hasSuffix("\\") }) else { return nil }
            return .string(unquote(text))
        }
        // `key:` with a map under it.
        if raw.isEmpty, isMapEntry(first) { return nil }
        return parseScalarOrArray(text)
    }

    /// The text of a `|` or `>` block. `nil` for the rare forms: an indent or `+` in the header, a
    /// first line that is blank, and lines indented further than the first in a `>` block.
    private static func blockText(_ header: String, _ lines: ArraySlice<String>) -> String? {
        guard ["|", "|-", ">", ">-"].contains(header), let first = lines.first else { return nil }
        let indent = first.prefix { $0 == " " }
        guard !indent.isEmpty, indent.count < first.count else { return nil }
        var text: [String] = []
        for line in lines {
            if line.allSatisfy(\.isWhitespace) {
                text.append("")
            } else if line.hasPrefix(indent) {
                text.append(String(line.dropFirst(indent.count)))
            } else {
                return nil
            }
        }
        let end = header.hasSuffix("-") ? "" : "\n"
        if header.hasPrefix("|") { return text.joined(separator: "\n") + end }
        guard !text.contains(where: { $0.first == " " || $0.first == "\t" }) else { return nil }
        return folded(text[...]) + end
    }

    /// Joins lines as YAML does: a line break is a space, and each blank line is a line break.
    private static func folded(_ lines: ArraySlice<String>) -> String {
        var text = lines.first ?? ""
        var blanks = 0
        for line in lines.dropFirst() {
            if line.isEmpty {
                blanks += 1
            } else {
                text += (blanks == 0 ? " " : String(repeating: "\n", count: blanks)) + line
                blanks = 0
            }
        }
        return text
    }

    /// How many brackets `text` opens and doesn't close, outside quotes. `nil` when it closes more
    /// than it opens.
    private static func openBrackets(_ text: String) -> Int? {
        var depth = 0
        var quote: Character?
        for character in text {
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                depth -= 1
                if depth < 0 { return nil }
            }
        }
        return depth
    }

    static func isBlankOrComment(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasPrefix("#")
    }

    /// If `line` is a block-array item (`^\s*-\s+item`), return its trimmed item text.
    static func blockArrayItem(_ line: String) -> String? {
        let stripped = String(line.drop(while: { $0 == " " || $0 == "\t" }))
        guard stripped.hasPrefix("-") else { return nil }
        let afterDash = stripped.dropFirst()
        // Require at least one whitespace after the dash (the `\s+` in `-\s+`).
        guard let firstAfter = afterDash.first, firstAfter == " " || firstAfter == "\t" else { return nil }
        return String(afterDash).trimmingCharacters(in: .whitespaces)
    }

    /// Also consumed by `FrontmatterDocument` for consistent scalar/array parsing semantics.
    static func parseScalarOrArray(_ raw: String) -> FrontmatterValue {
        if ["true", "True", "TRUE"].contains(raw) { return .bool(true) }
        if ["false", "False", "FALSE"].contains(raw) { return .bool(false) }
        if raw.hasPrefix("["), raw.hasSuffix("]") {
            let inner = String(raw.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            if inner.isEmpty { return .array([]) }
            // `omittingEmptySubsequences: false` matches JS `String.split(",")`, which keeps empties.
            return .array(
                inner.split(separator: ",", omittingEmptySubsequences: false)
                    .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
            )
        }
        return .string(unquote(raw))
    }

    /// Strip a single layer of matching `"` or `'` quotes and decode YAML escapes, else return as-is.
    ///
    /// - Double-quoted scalars: single-pass `\` decoding — `\"`→`"`, `\\`→`\`, `\n`→newline,
    ///   `\t`→tab; unknown sequences keep both the backslash and the following character.
    /// - Single-quoted scalars: `''`→`'` (YAML single-quote doubling). No backslash processing.
    /// - Unquoted scalars: returned unchanged.
    static func unquote(_ s: String) -> String {
        guard s.count >= 2 else { return s }
        if s.hasPrefix("\"") && s.hasSuffix("\"") {
            return decodeDoubleQuoted(String(s.dropFirst().dropLast()))
        }
        if s.hasPrefix("'") && s.hasSuffix("'") {
            // YAML single-quoted: only escape is '' → '
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return s
    }

    /// The index of the opening `---` fence line in an LF-normalized `lines` array, or `nil` when the
    /// content doesn't start with a fence. Astro accepts a byte order mark or blank lines before it,
    /// and spaces after it, so an editor must find that block too and not write a second one (#2811).
    static func openingFenceIndex(of lines: [String]) -> Int? {
        func isBlank(_ line: String) -> Bool {
            line.unicodeScalars.allSatisfy { $0.properties.isWhitespace || $0 == "\u{FEFF}" }
        }
        guard let index = lines.firstIndex(where: { !isBlank($0) }) else { return nil }
        let line = index == 0 && lines[0].hasPrefix("\u{FEFF}") ? String(lines[0].dropFirst()) : lines[index]
        return line.hasPrefix("---") && line.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" } ? index : nil
    }

    /// The index of the closing `---` fence line in an LF-normalized `lines` array — or `nil` when
    /// the content doesn't start with a fence (see ``openingFenceIndex(of:)``) or the
    /// fence is unterminated. Line-based companion to `parse`'s regex for the in-place editors
    /// (`FrontmatterDocument`, `PageTitleEditor`, `SyndicationFrontmatter`) that need *line
    /// indices*, not just the block text. Normalize CRLF away before splitting.
    static func closingFenceIndex(of lines: [String]) -> Int? {
        guard let opening = openingFenceIndex(of: lines) else { return nil }
        // `dropFirst()` yields an `ArraySlice`, so the returned index is valid in `lines`.
        // As for `parse` and Astro, the first line that starts with `---` ends the block.
        return lines.dropFirst(opening + 1).firstIndex { $0.hasPrefix("---") }
    }

    /// Render a scalar as a double-quoted YAML value that `parse`/`unquote` reads back verbatim.
    /// Order matters: backslash first, then the quote, then control characters — a literal
    /// newline in the value (e.g. a pasted multi-line title or description) must become `\n`, or
    /// it would break `---` fence detection on re-parse. `decodeDoubleQuoted` reverses each of
    /// these. Shared by every frontmatter writer (`FrontmatterDocument`, `PageTitleEditor`).
    static func doubleQuoted(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    /// Single-pass YAML double-quoted escape decoder. Processes each character once so that
    /// `\\n` (two source chars) decodes to `\` + `n` (not newline), guarding the chained-replace
    /// pitfall.
    static func decodeDoubleQuoted(_ inner: String) -> String {
        var result = ""
        result.reserveCapacity(inner.unicodeScalars.count)
        var idx = inner.startIndex
        while idx < inner.endIndex {
            let ch = inner[idx]
            if ch == "\\" {
                let next = inner.index(after: idx)
                if next < inner.endIndex {
                    switch inner[next] {
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    case "n":  result.append("\n")
                    case "r":  result.append("\r")
                    case "t":  result.append("\t")
                    default:
                        // Unknown escape: keep backslash + char unchanged.
                        result.append("\\")
                        result.append(inner[next])
                    }
                    idx = inner.index(after: next)
                } else {
                    // Trailing backslash with no following char — keep it.
                    result.append("\\")
                    idx = next
                }
            } else {
                result.append(ch)
                idx = inner.index(after: idx)
            }
        }
        return result
    }
}
