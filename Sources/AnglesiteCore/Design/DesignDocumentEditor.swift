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
    /// scalar (`description: >` and its indented lines) becomes one line. A path inside a one-line
    /// flow mapping (`type.body.size` in `body: { size: 17 }`) is changed inside the braces. A path
    /// the file does not define is added to the front matter when `addingMissing` is `true` —
    /// under its existing group when there is one, or inside the flow mapping that holds its
    /// group; a file with no front matter gets one — and skipped otherwise. A path under any
    /// other scalar is skipped, since adding it would repeat that key.
    ///
    /// - Parameters:
    ///   - markdown: The file's current text.
    ///   - values: Dot path → new value.
    ///   - addingMissing: Whether to add paths the file does not define yet.
    /// - Returns: The edited text.
    public static func settingValues(_ markdown: String, _ values: [String: String], addingMissing: Bool = true) -> String {
        var text = Text(markdown)
        var lines = text.lines
        var missing: [(path: String, value: String)] = []
        for path in values.keys.sorted() {
            let value = values[path] ?? ""
            let keys = YAMLLines.scan(lines)
            if let entry = keys.first(where: { $0.path == path && $0.isScalar }) {
                lines.replaceSubrange(entry.lines, with: [YAMLLines.replacingValue(in: lines[entry.line], with: value)])
            } else if let owner = scalarAncestor(of: path, in: keys) {
                if let edited = YAMLLines.settingFlowValue(
                    in: lines[owner.key.line], path: owner.rest, to: value, adding: addingMissing) {
                    lines[owner.key.line] = edited
                }
            } else if addingMissing {
                missing.append((path, value))
            }
        }
        for (path, value) in missing {
            lines = inserting(path: path, value: value, into: lines)
        }
        text.lines = lines
        return text.string
    }

    /// The nearest key above `path` that holds a value rather than a group — the line of a flow
    /// mapping such as `body: { size: 17 }` for `type.body.size` — with the rest of the path below
    /// it.
    static func scalarAncestor(of path: String, in keys: [YAMLLines.Key]) -> (key: YAMLLines.Key, rest: [String])? {
        let components = path.split(separator: ".").map(String.init)
        guard components.count > 1 else { return nil }
        for depth in stride(from: components.count - 1, to: 0, by: -1) {
            let prefix = components[0..<depth].joined(separator: ".")
            if let key = keys.first(where: { $0.path == prefix && $0.isScalar }) {
                return (key, Array(components[depth...]))
            }
        }
        return nil
    }

    /// Removes the scalar at each of `paths` (its line, or its block scalar's lines). Groups and
    /// paths the file does not define are left as they are.
    ///
    /// - Parameters:
    ///   - markdown: The file's current text.
    ///   - paths: Dot paths such as `description`.
    /// - Returns: The edited text.
    public static func removingValues(_ markdown: String, _ paths: Set<String>) -> String {
        var text = Text(markdown)
        for path in paths.sorted() {
            guard let entry = YAMLLines.scan(text.lines).first(where: { $0.path == path && $0.isScalar }) else { continue }
            text.lines.removeSubrange(entry.lines)
        }
        return text.string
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
        let lines = Text(markdown).lines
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
        var text = Text(markdown)
        var lines = text.lines
        let block = items.map { "- \($0)" }
        let outline = headings(of: lines)

        guard let sectionIndex = sectionLine(outline, section) else {
            // No such section: add it, with the subsection, at the end of the file.
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            lines += ["", "## \(section[0])", "", "### \(subsection)", ""] + block + [""]
            text.lines = lines
            return text.string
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
        text.lines = lines
        return text.string
    }

    /// `markdown` without Anglesite's ownership marker, so a file the owner has now edited is
    /// theirs and later design applies keep its text (``GeneratedDesignDocument``).
    public static func removingOwnershipMarker(_ markdown: String) -> String {
        var text = Text(markdown)
        func dropMarker(at index: Int) {
            text.lines.remove(at: index)
            while index < text.lines.count, text.lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                text.lines.remove(at: index)
            }
        }
        if text.lines.first == GeneratedDesignDocument.marker {
            dropMarker(at: 0)
        } else if text.lines.count > 1, isFence(text.lines[0]), text.lines[1] == GeneratedDesignDocument.frontMatterMarker {
            text.lines.remove(at: 1)
        } else if let close = frontMatterClose(text.lines), close + 1 < text.lines.count,
                  text.lines[close + 1] == GeneratedDesignDocument.marker {
            // A pre-design.md generated file that an edit gave front matter: the old marker now
            // sits right after it.
            dropMarker(at: close + 1)
            text.lines.insert("", at: close + 1)
        }
        return text.string
    }

    // MARK: - Lines

    /// A file's text as `\n` lines, with how to put it back. `"\r\n"` is one Character in
    /// Swift, so Windows line ends are turned into `\n` first (splitting on `"\n"` alone keeps
    /// a `\r` on every line on macOS and doesn't split at all on Linux), and a byte-order mark
    /// is set aside so the front matter's `---` is still the first line.
    struct Text {
        var lines: [String]
        let crlf: Bool
        let bom: Bool

        init(_ markdown: String) {
            bom = markdown.hasPrefix("\u{FEFF}")
            let body = bom ? String(markdown.dropFirst()) : markdown
            crlf = body.contains("\r\n")
            lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        }

        /// The lines joined again with the file's own line ends and byte-order mark.
        var string: String {
            let joined = lines.joined(separator: crlf ? "\r\n" : "\n")
            return bom ? "\u{FEFF}" + joined : joined
        }
    }

    /// `true` for a `---` front-matter fence, allowing trailing spaces as the parser does.
    static func isFence(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces) == "---"
    }

    /// The closing fence's index when `lines` opens with front matter.
    static func frontMatterClose(_ lines: [String]) -> Int? {
        guard let first = lines.first, isFence(first) else { return nil }
        return lines.dropFirst().firstIndex(where: isFence)
    }

    // MARK: - Headings

    static func normalized(_ heading: String) -> String {
        heading.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces)
    }

    /// Every ATX heading outside the front matter and code fences, with its line and level.
    static func headings(of lines: [String]) -> [(line: Int, level: Int, text: String)] {
        var result: [(line: Int, level: Int, text: String)] = []
        var start = 0
        if let close = frontMatterClose(lines) { start = close + 1 }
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

    /// Adds `path: value` under the deepest group of `path` the file already has — in the front
    /// matter or in a fenced `yaml` block, so a group is never split into two top-level keys —
    /// or, when it has none, at the end of the front matter (creating it when the file has none).
    private static func inserting(path: String, value: String, into original: [String]) -> [String] {
        var lines = original
        let components = path.split(separator: ".").map(String.init)
        let keys = YAMLLines.scan(lines)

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
            // After the group's last line: every later key in its region that is deeper than it.
            let after = keys.filter { $0.line > group.line && $0.regionEnd == group.regionEnd }
            let end = after.first(where: { $0.indent <= group.indent })?.line ?? group.regionEnd
            var last = end
            while last > group.line + 1, lines[last - 1].trimmingCharacters(in: .whitespaces).isEmpty { last -= 1 }
            insertAt = last
            baseIndent = after.first(where: { $0.indent > group.indent })?.indent ?? group.indent + 2
        } else {
            if frontMatterClose(lines) == nil {
                lines = ["---", "---"] + (lines == [""] ? [""] : lines)
            }
            guard let close = frontMatterClose(lines) else { return lines }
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
    /// its own for it. The dark palette (`dark-color-…` keys, see
    /// ``DesignDocumentTokenMapping/darkKeyPrefix``) goes under `colors.dark`, with the dark link
    /// colour as `colors.dark.link`. Template tokens with no entry — `color-link` (a `var()`) and
    /// the decoration lightness range (derived from the background) — never go into a
    /// `DESIGN.md`.
    public static let defaultPaths: [(cssVar: String, path: String)] = [
        ("color-primary", "colors.primary"),
        ("color-accent", "colors.accent"),
        ("color-background", "colors.background"),
        ("color-surface", "colors.surface"),
        ("color-text", "colors.text"),
        ("color-text-muted", "colors.text-muted"),
        ("color-success", "colors.success"),
        ("color-danger", "colors.error"),
        // Each group's tokens stay together: the generated front matter opens a group once, so
        // the dark palette sits inside `colors`, right after the light one.
        ("dark-color-primary", "colors.dark.primary"),
        ("dark-color-accent", "colors.dark.accent"),
        ("dark-color-background", "colors.dark.background"),
        ("dark-color-surface", "colors.dark.surface"),
        ("dark-color-text", "colors.dark.text"),
        ("dark-color-text-muted", "colors.dark.text-muted"),
        ("dark-color-success", "colors.dark.success"),
        ("dark-color-danger", "colors.dark.error"),
        ("color-link-dark", "colors.dark.link"),
        ("font-heading", "typography.headline-lg.fontFamily"),
        ("font-size-h1", "typography.headline-lg.fontSize"),
        ("font-size-h2", "typography.headline-md.fontSize"),
        ("font-size-h3", "typography.headline-sm.fontSize"),
        ("font-body", "typography.body-md.fontFamily"),
        ("font-size-body", "typography.body-md.fontSize"),
        ("line-height-body", "typography.body-md.lineHeight"),
        ("spacing-unit", "spacing.unit"),
        ("radius-sm", "rounded.sm"),
        ("radius-md", "rounded.md"),
        ("radius-lg", "rounded.lg"),
        ("shadow-sm", "shadows.sm"),
        ("shadow-md", "shadows.md"),
        ("content-width", "layout.content-width"),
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
        // A file that keeps its colours in the spec's `colors.light` group gets new ones there
        // too; a flat `colors.surface` next to `colors.light.background` would win on the next
        // read and swap the two.
        let lightGroup = sources.values.contains { $0.hasPrefix("colors.light.") }
        let defaults = Dictionary(defaultPaths.map { entry -> (String, String) in
            guard lightGroup, entry.path.hasPrefix("colors."), !entry.path.hasPrefix("colors.dark.") else {
                return (entry.cssVar, entry.path)
            }
            return (entry.cssVar, "colors.light." + entry.path.dropFirst("colors.".count))
        }, uniquingKeysWith: { first, _ in first })
        // A path another slot already reads from is never a default: with `colors.surface` as
        // the page background, a card colour written there would overwrite it.
        let taken = Set(sources.values)
        var values: [String: String] = [:]
        for token in cssVars.keys.sorted() {
            guard let value = cssVars[token] else { continue }
            var source = sources[token]
            if source != nil, mapping.cssVars[token]?.lowercased() == value.lowercased() { continue }
            if token == "font-heading", source != nil, source == sources["font-body"] { source = nil }
            if let source {
                values[source] = value
            } else if let path = defaults[token], !taken.contains(path) {
                values[path] = value
            }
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
        let synced = DesignDocumentEditor.settingValues(markdown, values(for: cssVars, in: markdown), addingMissing: false)
        return updatingTableRows(synced, to: cssVars)
    }

    /// `markdown` with each body table row of the form ``| `--token` | `value` |`` (the tables a
    /// generated `DESIGN.md` lists its values in) set to `cssVars`' value, so the prose never
    /// disagrees with the front matter after the file becomes the owner's. Rows inside fenced
    /// blocks and rows for other tokens are left as they are.
    static func updatingTableRows(_ markdown: String, to cssVars: [String: String]) -> String {
        var text = DesignDocumentEditor.Text(markdown)
        var start = 0
        if let close = DesignDocumentEditor.frontMatterClose(text.lines) { start = close + 1 }
        guard start < text.lines.count else { return markdown }
        var fence: MarkdownFence?
        var changed = false
        for index in start..<text.lines.count {
            let line = text.lines[index]
            if let open = fence {
                if open.closes(line) { fence = nil }
                continue
            }
            if let opening = MarkdownFence.opening(line) {
                fence = opening
                continue
            }
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            // "", "`--token`", "`value`", ""
            guard cells.count == 4, cells[0].isEmpty, cells[3].isEmpty,
                  cells[1].hasPrefix("`--"), cells[1].hasSuffix("`"), cells[2].hasPrefix("`"), cells[2].hasSuffix("`"),
                  cells[2].count >= 2 else { continue }
            let token = String(cells[1].dropFirst(3).dropLast())
            guard let value = cssVars[token], !value.contains("`"), !value.contains("|"),
                  String(cells[2].dropFirst().dropLast()) != value else { continue }
            text.lines[index] = "| `--\(token)` | `\(value)` |"
            changed = true
        }
        return changed ? text.string : markdown
    }

    /// `true` when every template value `markdown`'s tokens map to equals `cssVars`' value — the
    /// file says nothing `global.css` doesn't already do. A file with no tokens matches. When
    /// `cssVars` has no dark palette at all (a stylesheet without a dark block, which drops those
    /// values on apply), the file's dark colours are not compared.
    ///
    /// - Parameters:
    ///   - markdown: A `DESIGN.md`.
    ///   - cssVars: The site's current template values, dark palette included — see
    ///     ``DesignApplyService/siteVars(in:)``.
    /// - Returns: Whether the two agree.
    public static func matches(_ markdown: String, cssVars: [String: String]) -> Bool {
        let mapped = DesignDocumentTokenMapping.map(DesignDocumentParser.parse(markdown)).cssVars
        let hasDarkPalette = cssVars.keys.contains(where: DesignApplyService.isDarkPaletteKey)
        return mapped.allSatisfy { key, value in
            key.hasPrefix("ui-lightness")
                || (!hasDarkPalette && DesignApplyService.isDarkPaletteKey(key))
                || cssVars[key].map { $0.lowercased() == value.lowercased() } ?? false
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
        /// `false` when the key opens a nested group (`colors:` with nothing, or only a comment,
        /// after it).
        let isScalar: Bool
        /// The index just past its region's last line (the closing fence).
        let regionEnd: Int
    }

    /// Every key in the file's front matter and fenced `yaml` blocks. Other fenced blocks — an
    /// example of the format inside a ```` ```markdown ```` block — are skipped whole.
    static func scan(_ lines: [String]) -> [Key] {
        var keys: [Key] = []
        var regions: [Range<Int>] = []
        var bodyStart = 0
        if let close = DesignDocumentEditor.frontMatterClose(lines) {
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
                let isScalar = !DesignDocumentParser.isEmptyValue(pair.1)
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
                keys.append(Key(
                    line: index - 1, lines: (index - 1)..<end, indent: indent, path: path, isScalar: isScalar,
                    regionEnd: region.upperBound))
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

    /// `line` — a key whose value is a one-line flow mapping, `body: { size: 17, leading: 1.5 }` —
    /// with the entry at `path` inside that mapping set to `value`, and everything else on the
    /// line kept as it was.
    ///
    /// - Parameters:
    ///   - line: The key's line.
    ///   - path: The keys below the line's own key, outermost first (`["size"]`).
    ///   - value: The new value.
    ///   - adding: Whether a missing last key is added at the end of its mapping.
    /// - Returns: The edited line, or `nil` when the line holds no flow mapping, a key on the way
    ///   is not a nested mapping, or the entry is missing and `adding` is `false`.
    static func settingFlowValue(in line: String, path: [String], to value: String, adding: Bool) -> String? {
        guard let colon = keyColon(in: line) else { return nil }
        let afterColon = line[line.index(after: colon)...]
        guard let open = afterColon.firstIndex(where: { $0 != " " }), line[open] == "{" else { return nil }
        let rest = String(line[open...])
        guard let close = DesignDocumentParser.closingBracket(in: rest),
              let edited = editingFlowMapping(String(rest[...close]), path: path, to: value, adding: adding) else { return nil }
        return String(line[..<open]) + edited + String(rest[rest.index(after: close)...])
    }

    /// `flow` — exactly `{ … }` — with the entry at `path` set; see
    /// `settingFlowValue(in:path:to:adding:)`.
    private static func editingFlowMapping(_ flow: String, path: [String], to value: String, adding: Bool) -> String? {
        let chars = Array(flow)
        guard chars.count >= 2, chars.first == "{", chars.last == "}", let wanted = path.first else { return nil }
        // Each entry's character range between the braces, split at top-level commas.
        var entries: [Range<Int>] = []
        var start = 1
        var depth = 0
        var quote: Character?
        var index = 1
        while index < chars.count - 1 {
            let c = chars[index]
            if let open = quote {
                if c == "\\", open == "\"" {
                    index += 2
                    continue
                }
                if c == open { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" || c == "[" || c == "(" {
                depth += 1
            } else if c == "}" || c == "]" || c == ")" {
                depth -= 1
            } else if c == ",", depth == 0 {
                entries.append(start..<index)
                start = index + 1
            }
            index += 1
        }
        entries.append(start..<(chars.count - 1))

        for entry in entries {
            let entryText = String(chars[entry])
            guard let pair = DesignDocumentParser.splitKey(entryText.trimmingCharacters(in: .whitespaces)),
                  pair.0 == wanted, let colon = keyColon(in: entryText) else { continue }
            // The value's extent inside the entry: after the colon and its spaces, before any
            // trailing spaces.
            var valueStart = entry.lowerBound + entryText.distance(from: entryText.startIndex, to: colon) + 1
            while valueStart < entry.upperBound, chars[valueStart] == " " { valueStart += 1 }
            var valueEnd = entry.upperBound
            while valueEnd > valueStart, chars[valueEnd - 1] == " " { valueEnd -= 1 }
            let replacement: String
            if path.count == 1 {
                let style = valueStart < valueEnd && (chars[valueStart] == "\"" || chars[valueStart] == "'")
                    ? String(chars[valueStart]) : ""
                replacement = flowFormatted(value, style: style)
            } else {
                guard valueStart < valueEnd, chars[valueStart] == "{",
                      let nested = editingFlowMapping(
                        String(chars[valueStart..<valueEnd]), path: Array(path.dropFirst()), to: value, adding: adding)
                else { return nil }
                replacement = nested
            }
            return String(chars[..<valueStart]) + replacement + String(chars[valueEnd...])
        }

        guard adding, path.count == 1 else { return nil }
        var end = chars.count - 1
        while end > 1, chars[end - 1] == " " { end -= 1 }
        let added = "\(wanted): \(flowFormatted(value, style: ""))"
        if end == 1 { return "{ \(added) }" }
        let separator = chars[end - 1] == "," ? " " : ", "
        return String(chars[..<end]) + separator + added + String(chars[end...])
    }

    /// `value` written for a flow mapping: plain when it is only letters, digits and `.`, `%`,
    /// `_` or `-` and the old value was plain, single-quoted when the old one was, and
    /// double-quoted otherwise — a comma, a brace or a `#` would end or break a plain value there.
    static func flowFormatted(_ value: String, style: String) -> String {
        let plain = !value.isEmpty && value.allSatisfy { $0.isLetter || $0.isNumber || ".%_-".contains($0) }
        if style.isEmpty, plain { return value }
        if style == "'", !value.contains("\n") { return "'" + value.replacingOccurrences(of: "'", with: "''") + "'" }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"" + escaped + "\""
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
        // A line break can't sit inside a one-line scalar: only the double-quoted style can
        // carry it, as `\n`.
        let multiline = value.contains(where: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" || $0 == "\t" })
        switch style {
        case "'" where !multiline:
            return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
        case "" where !multiline:
            // Plain only when YAML reads it back as this text: not a boolean, null or number.
            let words: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~"]
            let safe = !value.isEmpty
                && value.allSatisfy { $0.isLetter || $0.isNumber || " .,%()_-+/".contains($0) }
                && !(value.first.map { " -".contains($0) } ?? true)
                && value.last != " "
                && !words.contains(value.lowercased())
                && Double(value) == nil
            if safe { return value }
            return quoted(value)
        default:
            return quoted(value)
        }
    }

    /// `value` as a double-quoted YAML scalar, with the escapes the parser reads.
    private static func quoted(_ value: String) -> String {
        var out = "\""
        for character in value {
            switch character {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n", "\r\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": break
            default: out.append(character)
            }
        }
        return out + "\""
    }
}
