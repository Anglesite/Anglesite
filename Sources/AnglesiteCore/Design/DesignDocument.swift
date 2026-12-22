import Foundation

/// A `DESIGN.md` file read back into data: its metadata, its design tokens flattened to dot
/// paths, and its `##` sections (#2555).
///
/// Follows the [Google Labs design.md spec](https://github.com/google-labs-code/design.md)
/// (`version: alpha`): tokens live in YAML front matter and/or fenced `yaml` blocks, all merged
/// into one tree, and prose sections carry the rationale. Files from other generators (Kunu
/// Labs, Stitch, hand-written) use the same shape. A file with no tokens at all (an Impeccable-
/// style Markdown-tables file, or Anglesite's own generated one before #2555) still parses — it
/// just has an empty ``tokens`` map, so the importer has nothing to apply.
public struct DesignDocument: Sendable, Equatable {
    /// One `##` section: its heading text and the Markdown body under it, up to the next `##`.
    public struct Section: Sendable, Equatable {
        /// The heading text without the `## ` prefix, trimmed.
        public let heading: String
        /// The Markdown between this heading and the next `##` heading, trimmed. Fenced `yaml`
        /// token blocks stay in it verbatim — they are part of what the author wrote there.
        public let body: String

        /// Creates a section.
        public init(heading: String, body: String) {
            self.heading = heading
            self.body = body
        }
    }

    /// The front matter's `name`, when present.
    public let name: String?
    /// The front matter's `description`, when present.
    public let description: String?
    /// The front matter's `version` (the spec is at `alpha`), when present.
    public let version: String?
    /// Every token scalar, keyed by its dot path below a top-level group — `colors.primary`,
    /// `typography.body-md.fontFamily`, `rounded.md`. `{path}` references are already resolved
    /// to the value they point at. Metadata keys (`name`, `description`, `version`, `omitted`)
    /// are not tokens and are not in this map.
    public let tokens: [String: String]
    /// The `##` sections, in file order.
    public let sections: [Section]
    /// Problems found while reading, worded for the import preview (a duplicate key, an
    /// unresolved reference, a line the reader skipped). Never fatal: what did parse is kept.
    public let warnings: [String]

    /// Creates a document. Public so tests and other readers can build one directly.
    public init(
        name: String?, description: String?, version: String?, tokens: [String: String],
        sections: [Section], warnings: [String]
    ) {
        self.name = name
        self.description = description
        self.version = version
        self.tokens = tokens
        self.sections = sections
        self.warnings = warnings
    }

    /// The first section whose heading matches one of `headings`, compared case-insensitively
    /// and with typographic apostrophes read as plain ones (`Do’s` = `Do's`) — the spec gives
    /// most sections an alias (`Overview` / `Brand & Style`).
    ///
    /// - Parameter headings: The heading and its aliases.
    /// - Returns: The section, or `nil` when the document has none of those headings.
    public func section(named headings: String...) -> Section? {
        func normalized(_ heading: String) -> String {
            heading.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        }
        let wanted = Set(headings.map(normalized))
        return sections.first { wanted.contains(normalized($0.heading)) }
    }
}

/// Reads a `DESIGN.md` file into a ``DesignDocument``.
///
/// The YAML reader is a deliberately small subset — block mappings by indentation, quoted and
/// plain scalars, block sequences of scalars, and one-line flow mappings
/// (`body: { size: 17, leading: 1.5 }`, as freedesignmd.com writes its type styles) — which is
/// all the design.md token schema and the generators that feed it use. That keeps the import free
/// of a new YAML dependency (`CONTRIBUTING.md` ▸ new dependencies need approval). A flow
/// sequence as a value (`spacing: [4, 8]`), anchors, tags and flow collections that span lines
/// are not part of the token schema; a line that uses them is skipped with a warning rather than
/// guessed at.
public enum DesignDocumentParser {
    /// Top-level front matter keys that are metadata, not token groups.
    static let metadataKeys: Set<String> = ["name", "description", "version", "omitted"]
    /// How many reference hops `resolveReferences(_:warnings:)` follows before it calls a
    /// reference circular.
    static let maxReferenceDepth = 16

    /// Parses `markdown` as a design.md document.
    ///
    /// - Parameter markdown: The whole file's text.
    /// - Returns: The parsed document. Never fails: an unreadable file is a document with no
    ///   tokens and, where it helps, a warning.
    public static func parse(_ markdown: String) -> DesignDocument {
        // A byte-order mark would hide the front matter's opening fence.
        let unmarked = markdown.hasPrefix("\u{FEFF}") ? String(markdown.dropFirst()) : markdown
        let text = unmarked.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = text.components(separatedBy: "\n")
        var warnings: [String] = []
        var tree: [String: YAMLNode] = [:]

        // Front matter: a `---` fence on the very first line.
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            let entries = parseBlock(Array(lines[1..<close]), warnings: &warnings)
            merge(entries, into: &tree, warnings: &warnings)
            lines = Array(lines[(close + 1)...])
        }

        // Body: `##` sections, and fenced `yaml` blocks anywhere in them. Every fence is tracked,
        // so a `## ` or a ```` ```yaml ```` line inside another block (an example of the format,
        // say) is neither a section nor tokens.
        var sections: [DesignDocument.Section] = []
        var heading: String?
        var bodyLines: [String] = []
        var fence: MarkdownFence?
        var yamlLines: [String] = []
        func closeSection() {
            if let heading {
                sections.append(.init(
                    heading: heading,
                    body: bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            bodyLines = []
        }
        for line in lines {
            if let open = fence {
                bodyLines.append(line)
                if open.closes(line) {
                    if open.isYAML {
                        let entries = parseBlock(yamlLines, warnings: &warnings)
                        merge(entries, into: &tree, warnings: &warnings)
                    }
                    fence = nil
                    yamlLines = []
                } else if open.isYAML {
                    yamlLines.append(line)
                }
                continue
            }
            if let opening = MarkdownFence.opening(line) {
                fence = opening
                bodyLines.append(line)
                continue
            }
            if line.hasPrefix("## ") {
                closeSection()
                heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                continue
            }
            bodyLines.append(line)
        }
        if fence?.isYAML == true { warnings.append("A yaml block at the end of the file has no closing ``` line.") }
        closeSection()

        var flat: [String: String] = [:]
        for (key, node) in tree where !metadataKeys.contains(key) {
            flatten(node, path: key, into: &flat)
        }
        let resolved = resolveReferences(flat, warnings: &warnings)

        return DesignDocument(
            name: tree["name"]?.scalar,
            description: tree["description"]?.scalar,
            version: tree["version"]?.scalar,
            tokens: resolved,
            sections: sections,
            warnings: warnings)
    }

    // MARK: - YAML subset

    /// One parsed YAML value: a scalar, a sequence of scalars, or a mapping.
    indirect enum YAMLNode {
        case scalar(String)
        case sequence([String])
        case mapping([(key: String, value: YAMLNode)])

        var scalar: String? {
            if case .scalar(let s) = self { return s }
            return nil
        }
    }

    /// One meaningful line: its indent (in spaces) and its content without the indent.
    private struct Line {
        let indent: Int
        let content: String
    }

    /// Parses one YAML block (front matter or a fenced block) into its top-level mapping.
    static func parseBlock(_ raw: [String], warnings: inout [String]) -> [(key: String, value: YAMLNode)] {
        var lines: [Line] = []
        for rawLine in raw {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let leading = rawLine.prefix { $0 == " " || $0 == "\t" }
            if leading.contains("\t") {
                warnings.append("Skipped a line indented with a tab: \(trimmed)")
                continue
            }
            lines.append(Line(indent: leading.count, content: String(rawLine.dropFirst(leading.count))))
        }
        var index = 0
        return parseMapping(lines, index: &index, indent: lines.first?.indent ?? 0, warnings: &warnings)
    }

    private static func parseMapping(
        _ lines: [Line], index: inout Int, indent: Int, warnings: inout [String]
    ) -> [(key: String, value: YAMLNode)] {
        var entries: [(key: String, value: YAMLNode)] = []
        while index < lines.count {
            let line = lines[index]
            if line.indent < indent { break }
            if line.indent > indent {
                warnings.append("Skipped a line with unexpected indentation: \(line.content)")
                index += 1
                continue
            }
            guard let pair = splitKey(line.content) else {
                warnings.append("Skipped a line that is not a `key: value` pair: \(line.content)")
                index += 1
                continue
            }
            let (key, rest) = pair
            index += 1
            if isEmptyValue(rest) {
                // A nested mapping or a block sequence follows on deeper lines.
                if index < lines.count, lines[index].indent > indent {
                    let childIndent = lines[index].indent
                    if lines[index].content.hasPrefix("- ") || lines[index].content == "-" {
                        let items = parseSequence(lines, index: &index, indent: childIndent)
                        entries.append((key: key, value: YAMLNode.sequence(items)))
                    } else {
                        let children = parseMapping(lines, index: &index, indent: childIndent, warnings: &warnings)
                        entries.append((key: key, value: YAMLNode.mapping(children)))
                    }
                } else if index < lines.count, lines[index].indent == indent, lines[index].content.hasPrefix("- ") {
                    // YAML allows a sequence at the same indent as its key.
                    let items = parseSequence(lines, index: &index, indent: indent)
                    entries.append((key: key, value: YAMLNode.sequence(items)))
                } else {
                    entries.append((key: key, value: YAMLNode.scalar("")))
                }
            } else if let style = rest.first, style == ">" || style == "|",
                      rest.dropFirst().allSatisfy({ "+-0123456789".contains($0) }) {
                // A block scalar: the deeper lines that follow are its text — joined with spaces
                // when folded (`>`), kept as lines when literal (`|`).
                var parts: [String] = []
                while index < lines.count, lines[index].indent > indent {
                    parts.append(lines[index].content)
                    index += 1
                }
                entries.append((key: key, value: YAMLNode.scalar(parts.joined(separator: style == ">" ? " " : "\n"))))
            } else if rest.hasPrefix("{"), let mapping = flowMapping(rest) {
                entries.append((key: key, value: mapping))
            } else if let value = scalarValue(rest) {
                entries.append((key: key, value: YAMLNode.scalar(value)))
            } else {
                warnings.append("Skipped `\(key)`: its value uses YAML the importer does not read (\(rest)).")
            }
        }
        return entries
    }

    private static func parseSequence(_ lines: [Line], index: inout Int, indent: Int) -> [String] {
        var items: [String] = []
        while index < lines.count, lines[index].indent == indent, lines[index].content.hasPrefix("-") {
            let item = lines[index].content.dropFirst().trimmingCharacters(in: .whitespaces)
            index += 1
            if splitKey(item) == nil || isQuoted(item), let value = scalarValue(item) {
                items.append(value)
            } else {
                // `- section: Motion` (an object item) — keep its first value, which is what
                // `omitted` entries carry; skip any deeper lines that belong to it.
                if let pair = splitKey(item), let value = scalarValue(pair.1) { items.append(value) }
                while index < lines.count, lines[index].indent > indent { index += 1 }
            }
        }
        return items
    }

    /// How deep one-line flow mappings may nest before the reader refuses the line.
    static let maxFlowDepth = 4

    /// Reads a one-line flow mapping — `{ size: 17, leading: 1.53, tracking: "-0.01em" }` — into
    /// a mapping node, so its entries become tokens like any block mapping's (`type.body.size`).
    /// A nested `{…}` is a nested mapping. A nested `[…]` of scalars is kept as a sequence, which
    /// holds no tokens, so the rest of the line still reads.
    ///
    /// - Parameters:
    ///   - raw: The value after `key:`, starting with `{`.
    ///   - depth: How deep this mapping is nested; refused at `maxFlowDepth`.
    /// - Returns: The mapping, or `nil` — the line is then skipped with a warning — for anything
    ///   else: no closing brace on the line, text after it other than a comment, an entry that is
    ///   not `key: value`, or deeper nesting.
    static func flowMapping(_ raw: String, depth: Int = 0) -> YAMLNode? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard depth < maxFlowDepth, s.first == "{", let close = closingBracket(in: s) else { return nil }
        let tail = s[s.index(after: close)...].trimmingCharacters(in: .whitespaces)
        guard tail.isEmpty || tail.hasPrefix("#") else { return nil }
        guard let items = flowItems(String(s[s.index(after: s.startIndex)..<close])) else { return nil }
        var entries: [(key: String, value: YAMLNode)] = []
        for item in items {
            guard let pair = splitKey(item), !pair.1.isEmpty else { return nil }
            let (key, rest) = pair
            if rest.first == "{" {
                guard let child = flowMapping(rest, depth: depth + 1) else { return nil }
                entries.append((key: key, value: child))
            } else if rest.first == "[" {
                guard let sequence = flowSequence(rest) else { return nil }
                entries.append((key: key, value: YAMLNode.sequence(sequence)))
            } else if let value = scalarValue(rest) {
                entries.append((key: key, value: YAMLNode.scalar(value)))
            } else {
                return nil
            }
        }
        return YAMLNode.mapping(entries)
    }

    /// The scalars of a flow sequence that is the whole of `raw` (`[a, "b"]`), or `nil` when it
    /// holds anything but scalars.
    static func flowSequence(_ raw: String) -> [String]? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.first == "[", let close = closingBracket(in: s), s.index(after: close) == s.endIndex,
              let items = flowItems(String(s[s.index(after: s.startIndex)..<close])) else { return nil }
        var values: [String] = []
        for item in items {
            guard let first = item.first, first != "{", first != "[", let value = scalarValue(item) else { return nil }
            values.append(value)
        }
        return values
    }

    /// The index of the bracket that closes the `{` or `[` that `s` starts with, skipping quoted
    /// text and nested brackets; `nil` when it does not close.
    static func closingBracket(in s: String) -> String.Index? {
        var depth = 0
        var quote: Character?
        var escaped = false
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if let open = quote {
                if escaped {
                    escaped = false
                } else if c == "\\", open == "\"" {
                    escaped = true
                } else if c == open {
                    quote = nil
                }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" || c == "[" || c == "(" {
                depth += 1
            } else if c == "}" || c == "]" || c == ")" {
                depth -= 1
                if depth == 0 { return i }
                if depth < 0 { return nil }
            }
            i = s.index(after: i)
        }
        return nil
    }

    /// `inner` — the text between a flow collection's brackets — split at its top-level commas,
    /// each item trimmed and empty ones (a trailing comma) dropped; `nil` when a quote or bracket
    /// is left open.
    static func flowItems(_ inner: String) -> [String]? {
        var items: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        var escaped = false
        for c in inner {
            if let open = quote {
                if escaped {
                    escaped = false
                } else if c == "\\", open == "\"" {
                    escaped = true
                } else if c == open {
                    quote = nil
                }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" || c == "[" || c == "(" {
                depth += 1
            } else if c == "}" || c == "]" || c == ")" {
                depth -= 1
                if depth < 0 { return nil }
            } else if c == ",", depth == 0 {
                items.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(c)
        }
        guard depth == 0, quote == nil else { return nil }
        items.append(current.trimmingCharacters(in: .whitespaces))
        return items.filter { !$0.isEmpty }
    }

    /// Splits `key: value` (or `key:`) at the first `:` that is followed by a space or the end of
    /// the line. Keys may be quoted.
    static func splitKey(_ content: String) -> (String, String)? {
        let chars = Array(content)
        let key: String
        let restStart: Int
        if let quote = chars.first, quote == "\"" || quote == "'" {
            guard let close = chars.dropFirst().firstIndex(of: quote) else { return nil }
            key = String(chars[1..<close])
            restStart = close + 1
            guard restStart < chars.count, chars[restStart] == ":" else { return nil }
        } else {
            var colon: Int?
            for i in chars.indices where chars[i] == ":" {
                if i + 1 == chars.count || chars[i + 1] == " " { colon = i; break }
            }
            guard let colon else { return nil }
            key = String(chars[..<colon]).trimmingCharacters(in: .whitespaces)
            restStart = colon
        }
        guard !key.isEmpty, !key.contains(" ") || isQuoted(content) else { return nil }
        return (key, String(chars[(restStart + 1)...]).trimmingCharacters(in: .whitespaces))
    }

    /// `true` when a key's value is nothing, or only a comment (`colors:  # brand palette`): YAML
    /// reads both as no value, so the key can open a group on the lines below it.
    static func isEmptyValue(_ rest: String) -> Bool {
        rest.isEmpty || (rest.hasPrefix("#") && scalarValue(rest) == "")
    }

    private static func isQuoted(_ s: String) -> Bool {
        guard let first = s.first else { return false }
        return first == "\"" || first == "'"
    }

    /// Reads a plain or quoted scalar, dropping a trailing ` # comment` from a plain one.
    /// Returns `nil` for YAML outside the subset (flow collections, which
    /// `flowMapping(_:depth:)` reads instead, anchors, tags, block scalars).
    ///
    /// One leniency: a plain value that is entirely a hex colour (`primary: #1A1C1E`) is read as
    /// that colour. Strict YAML reads it as a comment (an empty value), but hand-written token
    /// files make this slip often, and the spec's own examples quote hex values for this reason.
    static func scalarValue(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return "" }
        if s.first == "\"" {
            // Scan for the first unescaped quote; `\"`, `\\`, `\n` and `\t` are YAML's escapes.
            var out = ""
            var escaped = false
            for c in s.dropFirst() {
                if escaped {
                    switch c {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    default: out.append(c)
                    }
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    return out
                } else {
                    out.append(c)
                }
            }
            return nil
        }
        if s.first == "'" {
            // YAML single quotes escape a quote by doubling it.
            var out = ""
            var iterator = s.dropFirst().makeIterator()
            while let c = iterator.next() {
                if c == "'" {
                    if let next = iterator.next(), next == "'" { out.append("'"); continue }
                    return out
                }
                out.append(c)
            }
            return nil
        }
        if let first = s.first, "{[&*!|>".contains(first) { return nil }
        if s.first == "#" {
            let hex = s.prefix { !$0.isWhitespace }
            let digits = hex.dropFirst()
            if [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) { return String(hex) }
            return ""
        }
        if let comment = s.range(of: " #") { return String(s[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces) }
        return s
    }

    // MARK: - Tree

    private static func merge(
        _ entries: [(key: String, value: YAMLNode)], into tree: inout [String: YAMLNode], warnings: inout [String]
    ) {
        for (key, value) in entries {
            if tree[key] != nil {
                // The spec makes a repeated top-level key an error; keep the first and say so.
                warnings.append("`\(key)` is defined more than once. The first one is used.")
                continue
            }
            tree[key] = value
        }
    }

    private static func flatten(_ node: YAMLNode, path: String, into flat: inout [String: String]) {
        switch node {
        case .scalar(let value):
            flat[path] = value
        case .sequence:
            break
        case .mapping(let entries):
            for (key, value) in entries { flatten(value, path: "\(path).\(key)", into: &flat) }
        }
    }

    /// Replaces each value that is exactly a `{path.to.token}` reference with the value it points
    /// at, following chains. A reference to a missing token, or a loop, leaves the token out and
    /// adds a warning.
    static func resolveReferences(_ flat: [String: String], warnings: inout [String]) -> [String: String] {
        var resolved: [String: String] = [:]
        for key in flat.keys.sorted() {
            var value = flat[key] ?? ""
            var hops = 0
            while let target = referenceTarget(value) {
                hops += 1
                guard hops <= maxReferenceDepth, let next = flat[target] else {
                    warnings.append(hops > maxReferenceDepth
                        ? "`\(key)` refers to itself through other tokens, so it is not used."
                        : "`\(key)` refers to `\(target)`, which the file does not define.")
                    value = ""
                    break
                }
                value = next
            }
            if !value.isEmpty { resolved[key] = value }
        }
        return resolved
    }

    /// The dot path inside a `{…}` reference, or `nil` when `value` is not one.
    static func referenceTarget(_ value: String) -> String? {
        let s = value.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("{"), s.hasSuffix("}"), s.count > 2 else { return nil }
        let inner = String(s.dropFirst().dropLast())
        guard !inner.contains("{"), !inner.contains(" ") else { return nil }
        return inner
    }
}

/// A Markdown code fence (```` ``` ```` or `~~~`, three or more): what opens it and what closes
/// it, so readers can skip every fenced block and read only the `yaml` ones (CommonMark's rule:
/// the closing fence uses the same character, at least as many of them, and nothing after).
struct MarkdownFence {
    /// The fence character, `` ` `` or `~`.
    let marker: Character
    /// How many fence characters opened the block.
    let length: Int
    /// The first word of the info string, lowercased (`yaml`, `swift`, or empty).
    let info: String

    /// The fence `line` opens, or `nil` when it opens none.
    static func opening(_ line: String) -> MarkdownFence? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let run = trimmed.prefix { $0 == marker }.count
        guard run >= 3 else { return nil }
        let info = trimmed.dropFirst(run).trimmingCharacters(in: .whitespaces)
        if marker == "`", info.contains("`") { return nil }
        let word = info.split(separator: " ").first.map { String($0).lowercased() } ?? ""
        return MarkdownFence(marker: marker, length: run, info: word)
    }

    /// `true` when `line` closes this fence.
    func closes(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let run = trimmed.prefix { $0 == marker }.count
        return run >= length && trimmed.dropFirst(run).trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// `true` for a `yaml`/`yml` block — the only kind that holds tokens.
    var isYAML: Bool { info == "yaml" || info == "yml" }
}
