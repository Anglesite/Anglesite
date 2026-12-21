import Foundation

/// Makes small, in-place edits to a `DESIGN.md` in the design.md format (#2555): sets, removes
/// or syncs token values and replaces a flat list of rules, and leaves every other byte of the
/// file as it was.
///
/// Writers go through this rather than re-rendering the file, because a `DESIGN.md` the owner
/// imported or wrote holds much more than Anglesite models (components, motion, prose). Per the
/// repo's edit rule, an edit changes only the lines for the values that changed, plus the minimum
/// structure they need — a missing group in the front matter, or the front matter itself — and
/// refuses an edit it cannot make safely rather than rewriting around it.
public enum DesignDocumentEditor {
    /// The text a new `DESIGN.md` starts from when the site has none.
    public static let emptyDocument = "---\nversion: alpha\n---\n"

    /// Sets each `values` entry — a dot path such as `colors.primary` or `name` — to its value.
    ///
    /// A path that the file already defines, in its front matter or in a fenced `yaml` block, is
    /// changed on its own line: same indent, same quoting style, same trailing comment. A block
    /// scalar (`description: >` and its indented lines) becomes one line. A path the file does not
    /// define is added to the front matter when `addingMissing` is `true` — under its existing
    /// group when there is one; a file with no front matter gets one — and skipped otherwise.
    ///
    /// - Parameters:
    ///   - markdown: The file's current text.
    ///   - values: Dot path → new value.
    ///   - addingMissing: Whether to add paths the file does not define yet.
    /// - Returns: The edited text.
    public static func settingValues(_ markdown: String, _ values: [String: String], addingMissing: Bool = true) -> String {
        var lines = markdown.components(separatedBy: "\n")
        var missing: [(path: String, value: String)] = []
        for path in values.keys.sorted() {
            let value = values[path] ?? ""
            let keys = YAMLLines.scan(lines)
            if let entry = keys.first(where: { $0.path == path && $0.isScalar }) {
                lines.replaceSubrange(entry.lines, with: [YAMLLines.replacingValue(in: lines[entry.line], with: value)])
            } else if addingMissing {
                missing.append((path, value))
            }
        }
        for (path, value) in missing {
            lines = inserting(path: path, value: value, into: lines)
        }
        return lines.joined(separator: "\n")
    }

    /// Removes the scalar at each of `paths` (its line, or its block scalar's lines). Groups and
    /// paths the file does not define are left as they are.
    ///
    /// - Parameters:
    ///   - markdown: The file's current text.
    ///   - paths: Dot paths such as `description`.
    /// - Returns: The edited text.
    public static func removingValues(_ markdown: String, _ paths: Set<String>) -> String {
        var lines = markdown.components(separatedBy: "\n")
        for path in paths.sorted() {
            guard let entry = YAMLLines.scan(lines).first(where: { $0.path == path && $0.isScalar }) else { continue }
            lines.removeSubrange(entry.lines)
        }
        return lines.joined(separator: "\n")
    }

    /// The items of the flat bullet list under `### subsection` inside `## section`, or `nil`
    /// when the subsection holds anything else — prose, a numbered list, nested items, a deeper
    /// heading. Callers show `nil` as rules that can only be edited in the file itself, because
    /// replacing such a subsection would drop what they don't show (`[]` means the subsection is
    /// missing or empty, and can be written).
    ///
    /// - Parameters:
    ///   - markdown: The file's text.
    ///   - section: The `##` heading and its aliases.
    ///   - subsection: The `###` heading.
    /// - Returns: The items, in order, or `nil`.
    public static func flatListItems(_ markdown: String, section: [String], subsection: String) -> [String]? {
        let lines = markdown.components(separatedBy: "\n")
        guard let range = subsectionBody(lines, section: section, subsection: subsection) else { return [] }
        var items: [String] = []
        for line in lines[range] {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard line.hasPrefix("- ") || line.hasPrefix("* ") else { return nil }
            let item = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if !item.isEmpty { items.append(item) }
        }
        return items
    }

    /// Replaces the flat list under `### subsection` inside `## section` with `items`, adding
    /// the subsection at the end of the section, or the section at the end of the file, when
    /// missing. Returns `nil` — the edit is refused — when the subsection holds more than a flat
    /// list (see ``flatListItems(_:section:subsection:)``).
    ///
    /// - Parameters:
    ///   - markdown: The file's current text.
    ///   - section: The `##` heading and its aliases; the first is used when adding it.
    ///   - subsection: The `###` heading.
    ///   - items: The new list items, without their `- `.
    /// - Returns: The edited text, or `nil`.
    public static func replacingFlatList(
        _ markdown: String, section: [String], subsection: String, items: [String]
    ) -> String? {
        guard flatListItems(markdown, section: section, subsection: subsection) != nil else { return nil }
        var lines = markdown.components(separatedBy: "\n")
        let block = items.map { "- \($0)" }
        let outline = headings(of: lines)

        guard let sectionIndex = sectionLine(outline, section) else {
            // No such section: add it, with the subsection, at the end of the file.
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            lines += ["", "## \(section[0])", "", "### \(subsection)", ""] + block + [""]
            return lines.joined(separator: "\n")
        }
        if let body = subsectionBody(lines, section: section, subsection: subsection) {
            var replacement = [""] + block
            // Keep a blank line before the next heading, or the file's final newline.
            if body.upperBound < lines.count || lines.last == "" { replacement.append("") }
            lines.replaceSubrange(body, with: replacement)
        } else {
            // Add the subsection after the section's last non-blank line.
            let sectionEnd = outline.first(where: { $0.line > sectionIndex && $0.level <= 2 })?.line ?? lines.count
            var insertAt = sectionEnd
            while insertAt > sectionIndex + 1, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty { insertAt -= 1 }
            var added = ["", "### \(subsection)", ""] + block
            if lines[insertAt...].contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { added.append("") }
            lines.insert(contentsOf: added, at: insertAt)
        }
        return lines.joined(separator: "\n")
    }

    /// `markdown` without Anglesite's ownership marker, so a file the owner has now edited is
    /// theirs and later design applies keep its text (``GeneratedDesignDocument``).
    public static func removingOwnershipMarker(_ markdown: String) -> String {
        // Work on `\n` lines and put Windows line ends back afterwards. (`"\r\n"` is one
        // Character in Swift, so splitting on `"\n"` alone misses it on some platforms.)
        let crlf = markdown.contains("\r\n")
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first == GeneratedDesignDocument.marker {
            lines.removeFirst()
<<<<<<< HEAD
            while lines.first?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { lines.removeFirst() }
        } else if lines.count > 1, bare(lines[0]) == "---", bare(lines[1]) == GeneratedDesignDocument.frontMatterMarker {
            lines.remove(at: 1)
=======
            while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
>>>>>>> claude/design-md-import
        }
        let joined = lines.joined(separator: "\n")
        return crlf ? joined.replacingOccurrences(of: "\n", with: "\r\n") : joined
    }

    // MARK: - Headings

    static func normalized(_ heading: String) -> String {
        heading.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces)
    }

    /// Every ATX heading outside the front matter and code fences, with its line and level.
    static func headings(of lines: [String]) -> [(line: Int, level: Int, text: String)] {
        var result: [(line: Int, level: Int, text: String)] = []
        var start = 0
        if lines.first == "---", let close = lines.dropFirst().firstIndex(of: "---") { start = close + 1 }
        var fence: MarkdownFence?
        for index in start..<lines.count {
            let line = lines[index]
            if let open = fence {
                if open.closes(line) { fence = nil }
                continue
            }
            if let opening = MarkdownFence.opening(line) {
                fence = opening
                continue
            }
            let hashes = line.prefix { $0 == "#" }.count
            guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { continue }
            result.append((index, hashes, String(line.dropFirst(hashes + 1))))
        }
        return result
    }

    private static func sectionLine(_ outline: [(line: Int, level: Int, text: String)], _ section: [String]) -> Int? {
        let names = Set(section.map(normalized))
        return outline.first(where: { $0.level == 2 && names.contains(normalized($0.text)) })?.line
    }

    /// The lines between `### subsection` (inside `## section`) and the next `#`–`###` heading,
    /// or `nil` when there is no such subsection. A deeper (`####`) heading stays inside the range,
    /// so `flatListItems(_:section:subsection:)` sees it and calls the list not flat.
    private static func subsectionBody(_ lines: [String], section: [String], subsection: String) -> Range<Int>? {
        let outline = headings(of: lines)
        guard let sectionIndex = sectionLine(outline, section) else { return nil }
        let sectionEnd = outline.first(where: { $0.line > sectionIndex && $0.level <= 2 })?.line ?? lines.count
        let wanted = normalized(subsection)
        guard let sub = outline.first(where: {
            $0.line > sectionIndex && $0.line < sectionEnd && $0.level == 3 && normalized($0.text) == wanted
        }) else { return nil }
        let end = outline.first(where: { $0.line > sub.line && $0.level <= 3 })?.line ?? lines.count
        return (sub.line + 1)..<end
    }

    // MARK: - Front matter insertion

    /// Adds `path: value` to the front matter (creating it when the file has none), under the
    /// deepest group of `path` the front matter already has.
    private static func inserting(path: String, value: String, into original: [String]) -> [String] {
        var lines = original
        if lines.first != "---" || lines.dropFirst().firstIndex(of: "---") == nil {
            lines = ["---", "---"] + (lines == [""] ? [""] : lines)
        }
        guard let close = lines.dropFirst().firstIndex(of: "---") else { return lines }
        let keys = YAMLLines.scan(lines).filter { $0.line < close }
        let components = path.split(separator: ".").map(String.init)

        // The deepest existing group that `path` belongs under.
        var depth = components.count - 1
        var group: YAMLLines.Key?
        while depth > 0 {
            let prefix = components[0..<depth].joined(separator: ".")
            if let found = keys.first(where: { $0.path == prefix && !$0.isScalar }) { group = found; break }
            depth -= 1
        }
        let insertAt: Int
        let baseIndent: Int
        if let group {
            // After the group's last line: every later key that is deeper than the group.
            let after = keys.filter { $0.line > group.line }
            let end = after.first(where: { $0.indent <= group.indent })?.line ?? close
            var last = end
            while last > group.line + 1, lines[last - 1].trimmingCharacters(in: .whitespaces).isEmpty { last -= 1 }
            insertAt = last
            baseIndent = after.first(where: { $0.indent > group.indent })?.indent ?? group.indent + 2
        } else {
            insertAt = close
            baseIndent = 0
        }
        var added: [String] = []
        for (offset, key) in components[depth..<(components.count - 1)].enumerated() {
            added.append(String(repeating: " ", count: baseIndent + offset * 2) + "\(key):")
        }
        let leafIndent = baseIndent + (components.count - 1 - depth) * 2
        added.append(String(repeating: " ", count: leafIndent) + "\(components[components.count - 1]): "
            + YAMLLines.formatted(value, style: ""))
        lines.insert(contentsOf: added, at: insertAt)
        return lines
    }
}

/// Keeps a `DESIGN.md`'s tokens in step with the template values a design apply writes (#2555).
public enum DesignDocumentSync {
    /// Template token → the design.md path Anglesite writes it under when a file has no token of
    /// its own for it. Template tokens with no entry — `color-link` (a `var()`), `color-link-dark`
    /// (the mapping has no dark slot to read it back from) and the decoration lightness range
    /// (derived from the background) — never go into a `DESIGN.md`.
    public static let defaultPaths: [(cssVar: String, path: String)] = [
        ("color-primary", "colors.primary"),
        ("color-accent", "colors.accent"),
        ("color-background", "colors.background"),
        ("color-surface", "colors.surface"),
        ("color-text", "colors.text"),
        ("color-text-muted", "colors.text-muted"),
        ("color-success", "colors.success"),
        ("color-danger", "colors.error"),
        ("font-heading", "typography.headline-lg.fontFamily"),
        ("font-body", "typography.body-md.fontFamily"),
        ("spacing-unit", "spacing.unit"),
        ("radius-sm", "rounded.sm"),
        ("radius-md", "rounded.md"),
        ("radius-lg", "rounded.lg"),
    ]

    /// The design.md path each of `cssVars` belongs at in `markdown`: the token the file already
    /// uses for that slot (so an imported file's `colors.tertiary` accent stays `tertiary`), or
    /// the default path. A heading font that shares the body's token gets its own path, so
    /// changing one does not change the other. A token whose current value already gives the
    /// template value (`Fraunces` for `Fraunces, system-ui, sans-serif`, `#abc` for `#aabbcc`)
    /// is left out, so the file keeps its own wording.
    ///
    /// - Parameters:
    ///   - cssVars: Template values, keyed without `--`.
    ///   - markdown: The `DESIGN.md` they go into.
    /// - Returns: Path → value, for the template values that have a path.
    public static func values(for cssVars: [String: String], in markdown: String) -> [String: String] {
        let mapping = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(markdown))
        let sources = mapping.sources
        let defaults = Dictionary(defaultPaths.map { ($0.cssVar, $0.path) }, uniquingKeysWith: { first, _ in first })
        var values: [String: String] = [:]
        for (token, value) in cssVars {
            var source = sources[token]
            if source != nil, mapping.cssVars[token]?.lowercased() == value.lowercased() { continue }
            if token == "font-heading", source != nil, source == sources["font-body"] { source = nil }
            guard let path = source ?? defaults[token] else { continue }
            values[path] = value
        }
        return values
    }

    /// `markdown` with the tokens it already defines set to `cssVars`' values — nothing added,
    /// nothing else changed. This is how a design apply keeps a `DESIGN.md` the owner (or an
    /// import) wrote in step with `global.css`, instead of skipping it and letting it go stale.
    ///
    /// - Parameters:
    ///   - markdown: The site's `DESIGN.md`.
    ///   - cssVars: The template values being applied.
    /// - Returns: The edited text; the same text when the file defines none of those tokens.
    public static func updatingExistingTokens(_ markdown: String, to cssVars: [String: String]) -> String {
        DesignDocumentEditor.settingValues(markdown, values(for: cssVars, in: markdown), addingMissing: false)
    }

    /// `true` when every template value `markdown`'s tokens map to equals `cssVars`' value — the
    /// file says nothing `global.css` doesn't already do. A file with no tokens matches.
    ///
    /// - Parameters:
    ///   - markdown: A `DESIGN.md`.
    ///   - cssVars: The site's current template values.
    /// - Returns: Whether the two agree.
    public static func matches(_ markdown: String, cssVars: [String: String]) -> Bool {
        let mapped = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(markdown)).cssVars
        return mapped.allSatisfy { key, value in
            key.hasPrefix("ui-lightness") || cssVars[key].map { $0.lowercased() == value.lowercased() } ?? false
        }
    }
}

/// Line-level view of the YAML in a design.md file: where each key sits, so an edit can change
/// one line and nothing else.
enum YAMLLines {
    /// One key inside a YAML region.
    struct Key {
        /// The key's line index in the file.
        let line: Int
        /// The key line plus, for a block scalar (`key: >`), its indented lines.
        let lines: Range<Int>
        /// Its indent in spaces.
        let indent: Int
        /// Its dot path from the region's top level.
        let path: String
        /// `false` when the key opens a nested group (`colors:` with nothing after it).
        let isScalar: Bool
    }

    /// Every key in the file's front matter and fenced `yaml` blocks. Other fenced blocks — an
    /// example of the format inside a ```` ```markdown ```` block — are skipped whole.
    static func scan(_ lines: [String]) -> [Key] {
        var keys: [Key] = []
        var regions: [Range<Int>] = []
        var bodyStart = 0
        if lines.first == "---", let close = lines.dropFirst().firstIndex(of: "---") {
            regions.append(1..<close)
            bodyStart = close + 1
        }
        var fence: MarkdownFence?
        var fenceStart = 0
        if bodyStart < lines.count {
            for index in bodyStart..<lines.count {
                if let open = fence {
                    if open.closes(lines[index]) {
                        if open.isYAML { regions.append((fenceStart + 1)..<index) }
                        fence = nil
                    }
                } else if let opening = MarkdownFence.opening(lines[index]) {
                    fence = opening
                    fenceStart = index
                }
            }
        }
        for region in regions {
            var stack: [(indent: Int, key: String)] = []
            var index = region.lowerBound
            while index < region.upperBound {
                let line = lines[index]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let indent = line.prefix { $0 == " " }.count
                index += 1
                if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("-") { continue }
                guard let pair = DesignDocumentParser.splitKey(String(line.dropFirst(indent))) else { continue }
                while let last = stack.last, last.indent >= indent { stack.removeLast() }
                let path = (stack.map(\.key) + [pair.0]).joined(separator: ".")
                let isScalar = !pair.1.isEmpty
                var end = index
                if let first = pair.1.first, first == "|" || first == ">" {
                    // A block scalar: its value is every following line indented deeper (or blank).
                    while end < region.upperBound {
                        let next = lines[end]
                        let nextIndent = next.prefix { $0 == " " }.count
                        guard next.trimmingCharacters(in: .whitespaces).isEmpty || nextIndent > indent else { break }
                        end += 1
                    }
                    while end > index, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
                }
                keys.append(Key(line: index - 1, lines: (index - 1)..<end, indent: indent, path: path, isScalar: isScalar))
                if !isScalar { stack.append((indent, pair.0)) }
                index = end
            }
        }
        return keys
    }

    /// `line` with its value replaced by `value`, keeping the key, the indent, the quoting style
    /// and any trailing comment. A block-scalar indicator (`>`, `|`) becomes a plain value.
    static func replacingValue(in line: String, with value: String) -> String {
        guard let colon = keyColon(in: line) else { return line }
        let head = line[...colon]
        let afterColon = line[line.index(after: colon)...]
        let leading = afterColon.prefix { $0 == " " }
        let raw = String(afterColon.dropFirst(leading.count))
        if let first = raw.first, first == "|" || first == ">" {
            return String(head) + " " + formatted(value, style: "")
        }
        let (style, tail) = scalarExtent(raw)
        return String(head) + (leading.isEmpty ? " " : String(leading)) + formatted(value, style: style) + tail
    }

    /// The `:` that ends the key on a key line.
    private static func keyColon(in line: String) -> String.Index? {
        var index = line.startIndex
        var quote: Character?
        while index < line.endIndex {
            let c = line[index]
            if let open = quote {
                if c == open { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ":" {
                let next = line.index(after: index)
                if next == line.endIndex || line[next] == " " { return index }
            }
            index = line.index(after: index)
        }
        return nil
    }

    /// The quoting style of a raw scalar (`"`, `'` or empty for plain) and whatever follows the
    /// scalar on the line — spaces and a comment.
    private static func scalarExtent(_ raw: String) -> (style: String, tail: String) {
        guard let first = raw.first else { return ("", "") }
        if first == "\"" || first == "'" {
            var index = raw.index(after: raw.startIndex)
            while index < raw.endIndex {
                if raw[index] == "\\", first == "\"" {
                    index = raw.index(after: index)
                    if index < raw.endIndex { index = raw.index(after: index) }
                    continue
                }
                if raw[index] == first {
                    let next = raw.index(after: index)
                    if first == "'", next < raw.endIndex, raw[next] == "'" {
                        index = raw.index(after: next)
                        continue
                    }
                    return (String(first), String(raw[next...]))
                }
                index = raw.index(after: index)
            }
            return (String(first), "")
        }
        if let comment = raw.range(of: " #") {
            let value = raw[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
            let tailStart = raw.index(raw.startIndex, offsetBy: value.count)
            return ("", String(raw[tailStart...]))
        }
        return ("", "")
    }

    /// `value` written in `style`: double-quoted, single-quoted, or plain when it is safe plain
    /// (anything YAML could read otherwise — a `#`, a `: `, a leading symbol — is double-quoted
    /// instead).
    static func formatted(_ value: String, style: String) -> String {
        switch style {
        case "'":
            return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
        case "":
            let safe = !value.isEmpty
                && value.allSatisfy { $0.isLetter || $0.isNumber || " .,%()_-+/".contains($0) }
                && !(value.first.map { " -".contains($0) } ?? true)
                && value.last != " "
            if safe { return value }
            fallthrough
        default:
            return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
    }
}
