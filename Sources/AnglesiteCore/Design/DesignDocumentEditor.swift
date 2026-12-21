import Foundation

/// Makes small, in-place edits to a `DESIGN.md` in the design.md format (#2555): sets token
/// values and replaces one subsection's text, and leaves every other byte of the file as it was.
///
/// The design settings pane writes through this rather than re-rendering the file, because a
/// `DESIGN.md` the owner imported or wrote holds much more than the pane shows (components,
/// motion, prose). Per the repo's edit rule, an edit changes only the lines for the values the
/// owner changed, plus the minimum structure they need — a missing group in the front matter, or
/// the front matter itself.
public enum DesignDocumentEditor {
    /// The text a new `DESIGN.md` starts from when the site has none.
    public static let emptyDocument = "---\nversion: alpha\n---\n"

    /// Sets each `values` entry — a dot path such as `colors.primary` or `name` — to its value.
    ///
    /// A path that the file already defines, in its front matter or in a fenced `yaml` block, is
    /// changed on its own line: same indent, same quoting style, same trailing comment. A path
    /// it does not define is added to the front matter, under its existing group when there is
    /// one; a file with no front matter gets one.
    ///
    /// - Parameters:
    ///   - markdown: The file's current text.
    ///   - values: Dot path → new value.
    /// - Returns: The edited text.
    public static func settingValues(_ markdown: String, _ values: [String: String]) -> String {
        var lines = markdown.components(separatedBy: "\n")
        var missing: [(path: String, value: String)] = []
        for path in values.keys.sorted() {
            let value = values[path] ?? ""
            let keys = YAMLLines.scan(lines)
            if let entry = keys.first(where: { $0.path == path && $0.isScalar }) {
                lines[entry.line] = YAMLLines.replacingValue(in: lines[entry.line], with: value)
            } else {
                missing.append((path, value))
            }
        }
        for (path, value) in missing {
            lines = inserting(path: path, value: value, into: lines)
        }
        return lines.joined(separator: "\n")
    }

    /// Replaces the text under `### subsection` inside `## section` with `body`, adding the
    /// subsection at the end of the section, or the section at the end of the file, when missing.
    /// Headings are matched as ``DesignDocument/section(named:)`` matches them.
    ///
    /// - Parameters:
    ///   - markdown: The file's current text.
    ///   - section: The `##` heading and its aliases; the first is used when adding it.
    ///   - subsection: The `###` heading.
    ///   - body: The new text, without the heading.
    /// - Returns: The edited text.
    public static func replacingSubsection(
        _ markdown: String, section: [String], subsection: String, body: String
    ) -> String {
        var lines = markdown.components(separatedBy: "\n")
        let block = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = Set(section.map(normalized))
        let outline = headings(of: lines)

        guard let sectionIndex = outline.first(where: { $0.level == 2 && names.contains(normalized($0.text)) })?.line else {
            // No such section: add it, with the subsection, at the end of the file.
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            lines += ["", "## \(section[0])", "", "### \(subsection)", "", block, ""]
            return lines.joined(separator: "\n")
        }
        let sectionEnd = outline.first(where: { $0.line > sectionIndex && $0.level <= 2 })?.line ?? lines.count
        let wanted = normalized(subsection)
        if let sub = outline.first(where: {
            $0.line > sectionIndex && $0.line < sectionEnd && $0.level == 3 && normalized($0.text) == wanted
        }) {
            let subEnd = outline.first(where: { $0.line > sub.line && $0.level <= 3 })?.line ?? lines.count
            var replacement = ["", block]
            if subEnd < lines.count { replacement.append("") }
            lines.replaceSubrange((sub.line + 1)..<subEnd, with: replacement)
        } else {
            // Add the subsection after the section's last non-blank line.
            var insertAt = sectionEnd
            while insertAt > sectionIndex + 1, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty { insertAt -= 1 }
            var added = ["", "### \(subsection)", "", block]
            let textFollows = lines[insertAt...].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if textFollows { added.append("") }
            lines.insert(contentsOf: added, at: insertAt)
        }
        return lines.joined(separator: "\n")
    }

    /// The bullet items under `### subsection` in `## section` — the lines starting `- ` or `* `,
    /// without the marker. Empty when the file has no such subsection.
    ///
    /// - Parameters:
    ///   - markdown: The file's text.
    ///   - section: The `##` heading and its aliases.
    ///   - subsection: The `###` heading.
    /// - Returns: The items, in order.
    public static func bulletItems(_ markdown: String, section: [String], subsection: String) -> [String] {
        let lines = markdown.components(separatedBy: "\n")
        let names = Set(section.map(normalized))
        let outline = headings(of: lines)
        guard let sectionIndex = outline.first(where: { $0.level == 2 && names.contains(normalized($0.text)) })?.line
        else { return [] }
        let sectionEnd = outline.first(where: { $0.line > sectionIndex && $0.level <= 2 })?.line ?? lines.count
        let wanted = normalized(subsection)
        guard let sub = outline.first(where: {
            $0.line > sectionIndex && $0.line < sectionEnd && $0.level == 3 && normalized($0.text) == wanted
        }) else { return [] }
        let subEnd = outline.first(where: { $0.line > sub.line && $0.level <= 3 })?.line ?? lines.count
        return lines[(sub.line + 1)..<subEnd].compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { return nil }
            let item = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            return item.isEmpty ? nil : item
        }
    }

    /// `markdown` without Anglesite's ownership marker, so a file the owner has now edited is
    /// theirs and later design applies leave it alone (``GeneratedDesignDocument``).
    public static func removingOwnershipMarker(_ markdown: String) -> String {
        var lines = markdown.components(separatedBy: "\n")
        if lines.first == GeneratedDesignDocument.marker {
            lines.removeFirst()
            while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        } else if lines.count > 1, lines[0] == "---", lines[1] == GeneratedDesignDocument.frontMatterMarker {
            lines.remove(at: 1)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Headings

    private static func normalized(_ heading: String) -> String {
        heading.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces)
    }

    /// Every `##`/`###` heading outside front matter and code fences, with its line and level.
    private static func headings(of lines: [String]) -> [(line: Int, level: Int, text: String)] {
        var result: [(line: Int, level: Int, text: String)] = []
        var start = 0
        if lines.first == "---", let close = lines.dropFirst().firstIndex(of: "---") { start = close + 1 }
        var inFence = false
        for index in start..<lines.count {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); continue }
            if inFence { continue }
            if line.hasPrefix("### ") {
                result.append((index, 3, String(line.dropFirst(4))))
            } else if line.hasPrefix("## ") {
                result.append((index, 2, String(line.dropFirst(3))))
            } else if line.hasPrefix("# ") {
                result.append((index, 1, String(line.dropFirst(2))))
            }
        }
        return result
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

/// Line-level view of the YAML in a design.md file: where each key sits, so an edit can change
/// one line and nothing else.
enum YAMLLines {
    /// One key line inside a YAML region.
    struct Key {
        /// Its line index in the file.
        let line: Int
        /// Its indent in spaces.
        let indent: Int
        /// Its dot path from the region's top level.
        let path: String
        /// `false` when the key opens a nested group (`colors:` with nothing after it).
        let isScalar: Bool
    }

    /// Every key in the file's front matter and fenced `yaml` blocks.
    static func scan(_ lines: [String]) -> [Key] {
        var keys: [Key] = []
        var regions: [Range<Int>] = []
        if lines.first == "---", let close = lines.dropFirst().firstIndex(of: "---") {
            regions.append(1..<close)
        }
        var fenceStart: Int?
        let bodyStart = regions.first.map { $0.upperBound + 1 } ?? 0
        if bodyStart < lines.count {
            for index in bodyStart..<lines.count {
                let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                if let start = fenceStart {
                    if trimmed.hasPrefix("```") { regions.append((start + 1)..<index); fenceStart = nil }
                } else if trimmed == "```yaml" || trimmed == "```yml" {
                    fenceStart = index
                } else if trimmed.hasPrefix("```") {
                    // Another language's block: skip to its end so its lines are not read as YAML.
                    fenceStart = nil
                }
            }
        }
        for region in regions {
            var stack: [(indent: Int, key: String)] = []
            for index in region {
                let line = lines[index]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("-") { continue }
                let indent = line.prefix { $0 == " " }.count
                guard let pair = DesignDocumentParser.splitKey(String(line.dropFirst(indent))) else { continue }
                while let last = stack.last, last.indent >= indent { stack.removeLast() }
                let path = (stack.map(\.key) + [pair.0]).joined(separator: ".")
                let isScalar = !pair.1.isEmpty
                keys.append(Key(line: index, indent: indent, path: path, isScalar: isScalar))
                if !isScalar { stack.append((indent, pair.0)) }
            }
        }
        return keys
    }

    /// `line` with its value replaced by `value`, keeping the key, the indent, the quoting style
    /// and any trailing comment.
    static func replacingValue(in line: String, with value: String) -> String {
        guard let colon = keyColon(in: line) else { return line }
        let head = line[...colon]
        let afterColon = line[line.index(after: colon)...]
        let leading = afterColon.prefix { $0 == " " }
        let raw = afterColon.dropFirst(leading.count)
        let (style, tail) = scalarExtent(String(raw))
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
            let value = raw[..<comment.lowerBound]
            let trimmedValue = value.trimmingCharacters(in: .whitespaces)
            let tailStart = raw.index(raw.startIndex, offsetBy: trimmedValue.count)
            return ("", String(raw[tailStart...]))
        }
        return ("", "")
    }

    /// `value` written in `style`: double-quoted, single-quoted, or plain when it is safe plain
    /// (anything that YAML could read otherwise — a `#`, a `: `, a leading symbol — is
    /// double-quoted instead).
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
