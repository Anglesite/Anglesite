import Foundation

/// The `/` command at the caret in a Markdown text (#2831), and the change that each block of the `/`
/// menu makes there. The page editor has the same menu, with the same rules, in
/// `JS/wysiwyg-engine/src/slash-menu.ts`; a post is Markdown text, so a block here is a line.
///
/// Positions are UTF-16, as in `NSTextView`.
public struct MarkdownSlashCommand: Equatable, Sendable {
    /// What was typed after the `/`.
    public var query: String
    /// The `/` and what was typed after it.
    public var range: NSRange

    /// One replacement in the text, and where the caret goes in the result.
    public struct Edit: Equatable, Sendable {
        public var range: NSRange
        public var replacement: String
        public var caret: Int
    }

    /// The command that ends at `caret`, or `nil` where there is none. A `/` counts only at the start of
    /// a line or after a space, so not in "and/or" or in a web address, and never in code or in the
    /// frontmatter, nor in a table, whose rows can't be another block. Only a whole file has frontmatter: in the body alone, `---` at the start is a line
    /// across the page.
    public init?(in text: NSString, caret: Int, isWholeFile: Bool) {
        guard caret > 0, caret <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: caret - line.location))
        // First, because this runs at each key, and the check for code reads all of the text before.
        guard let slash = before.range(of: "(?<!\\S)/[^\\s/]*$", options: .regularExpression) else { return nil }
        let command = before[slash]
        let length = command.utf16.count
        guard before.filter({ $0 == "`" }).count.isMultiple(of: 2),
              !Self.isInCodeOrFrontmatter(lineAt: line.location, of: text, isWholeFile: isWholeFile),
              Self.lastRow(ofTableAt: line.location, in: text) == nil else { return nil }
        query = String(command.dropFirst())
        range = NSRange(location: caret - length, length: length)
    }

    private enum Surroundings { case text, code, frontmatter }

    private static func isInCodeOrFrontmatter(lineAt location: Int, of text: NSString, isWholeFile: Bool) -> Bool {
        surroundings(ofLineAt: location, in: text, isWholeFile: isWholeFile) != .text
    }

    private static func surroundings(ofLineAt location: Int, in text: NSString, isWholeFile: Bool) -> Surroundings {
        var fence: String?
        var isFrontmatter = false
        var start = 0
        while start < location {
            let range = text.lineRange(for: NSRange(location: start, length: 0))
            let line = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            if isFrontmatter {
                isFrontmatter = line != "---"
            } else if start == 0, isWholeFile, line == "---" {
                isFrontmatter = true
            } else if let open = fence {
                if line.hasPrefix(open), line.allSatisfy({ $0 == open.first }) { fence = nil }
            } else if let match = line.range(of: "^(`{3,}|~{3,})", options: .regularExpression) {
                fence = String(line[match])
            }
            start = NSMaxRange(range)
        }
        return isFrontmatter ? .frontmatter : fence != nil ? .code : .text
    }

    /// What the line at `caret` is, as the id of a block of the `/` menu, or `h1` to `h6`: the check mark
    /// in the Format menu. `nil` in a table, in the frontmatter, and on a line across the page.
    public static func textType(at caret: Int, in text: NSString, isWholeFile: Bool) -> String? {
        guard caret >= 0, caret <= text.length else { return nil }
        let place = Lines.line(of: text, at: caret).line
        let line = text.substring(with: place)
        switch surroundings(ofLineAt: place.location, in: text, isWholeFile: isWholeFile) {
        case .frontmatter: return nil
        case .code: return "pre"
        case .text: break
        }
        if isFence(line) { return "pre" }
        if isWholeFile, place.location == 0, line.hasPrefix("---") { return nil }
        if line.range(of: "^[ ]{0,3}([-*_])[ \\t]*(\\1[ \\t]*){2,}$", options: .regularExpression) != nil { return nil }
        if lastRow(ofTableAt: place.location, in: text) != nil { return nil }
        if let marks = line.range(of: "^[ ]{0,3}#{1,6}(?=[ \\t]|$)", options: .regularExpression) {
            return "h\(line[marks].filter { $0 == "#" }.count)"
        }
        switch kind(of: line) {
        case .bullets: return "ul"
        case .numbers: return "ol"
        case .quote: return "blockquote"
        case .blank, .other: return "p"
        }
    }

    /// The last line of the table that the line at `location` is in, or `nil` outside a table. The names
    /// of the columns come first, then the line of dashes, and an empty line ends the table.
    private static func lastRow(ofTableAt location: Int, in text: NSString) -> NSRange? {
        func isBlank(_ line: NSRange) -> Bool { text.substring(with: line).allSatisfy(\.isWhitespace) }
        var place = Lines.line(of: text, at: location)
        guard !isBlank(place.line) else { return nil }
        while place.all.location > 0 {
            let above = Lines.line(of: text, at: place.all.location - 1)
            if isBlank(above.line) { break }
            place = above
        }
        var previous: NSRange?
        var start: Int?
        while true {
            let line = text.substring(with: place.line)
            if start == nil, let names = previous, line.contains("-"), text.substring(with: names).contains("|"),
               line.range(of: "^[ \\t]*\\|?[ \\t]*:?-+:?[ \\t]*(\\|[ \\t]*:?-+:?[ \\t]*)*\\|?[ \\t]*$", options: .regularExpression) != nil {
                start = names.location
            }
            previous = place.line
            guard NSMaxRange(place.all) < text.length else { break }
            let next = Lines.line(of: text, at: NSMaxRange(place.all))
            if isBlank(next.line) { break }
            place = next
        }
        return start.flatMap { $0 <= location ? place.line : nil }
    }

    // MARK: - The change

    private enum Kind { case bullets, numbers, quote, blank, other }

    /// What the choice of the block `id` (`WYSIWYGSlashMenuItem.id`) does. The line becomes that block,
    /// with the text that is in it. A line across the page and a table go after the text. `nil` for a block that
    /// Markdown has no mark for.
    public func edit(choosing id: String, in text: NSString) -> Edit? {
        Self.edit(choosing: id, in: text, command: range)
    }

    /// The text types of the Format menu: each line of `selection` becomes the block `id`, by the same rules.
    /// A list or a quote that all of the lines are in already ends, as in other Mac text editors. `nil` in
    /// code and in the frontmatter.
    public static func turn(_ selection: NSRange, into id: String, in text: NSString, isWholeFile: Bool) -> Edit? {
        let all = text.lineRange(for: selection)
        var lines: [NSRange] = []
        var start = all.location
        while start < NSMaxRange(all) {
            let found = Lines.line(of: text, at: start)
            lines.append(found.line)
            start = NSMaxRange(found.all)
        }
        // An empty line between two others stays empty. Alone, it becomes the block.
        lines.removeAll { text.substring(with: $0).allSatisfy(\.isWhitespace) }
        if lines.isEmpty { lines = [Lines(text: text, at: selection.location).current] }
        // Code and frontmatter can start in the selection.
        let end = NSRange(location: NSMaxRange(lines[lines.count - 1]), length: 0)
        guard !isInCodeOrFrontmatter(lineAt: all.location, of: text, isWholeFile: isWholeFile),
              !isInCodeOrFrontmatter(lineAt: end.location, of: text, isWholeFile: isWholeFile),
              !(isWholeFile && all.location == 0 && text.substring(with: lines[0]).hasPrefix("---")),
              !lines.contains(where: {
                  isFence(text.substring(with: $0)) || lastRow(ofTableAt: $0.location, in: text) != nil
              }) else { return nil }

        let ending: [String: Kind] = ["ul": .bullets, "ol": .numbers, "blockquote": .quote]
        let endsBlock = lines.allSatisfy { kind(of: text.substring(with: $0)) == ending[id] }
        let id = endsBlock ? "p" : id

        if id == "pre", lines.count > 1 {
            // The lines are one block of code, and stay as they are in it.
            let whole = NSRange(location: lines[0].location, length: end.location - lines[0].location)
            let opening = Lines(text: text, at: whole.location).gapBefore(.other, indent: "") + "```\n"
            let closing = "\n```" + Lines(text: text, at: end.location).gapAfter(.other, indent: "")
            return Edit(
                range: whole, replacement: opening + text.substring(with: whole) + closing,
                caret: max(selection.location, whole.location) + opening.utf16.count)
        }

        let result = NSMutableString(string: text as String)
        var caret = selection.location
        for (index, line) in lines.enumerated() {
            let place = selection.length == 0 ? selection.location : NSMaxRange(line) + result.length - text.length
            guard let edit = edit(
                choosing: id, in: result, command: NSRange(location: place, length: 0), isLast: index == lines.count - 1)
            else { return nil }
            result.replaceCharacters(in: edit.range, with: edit.replacement)
            caret = edit.caret
        }
        let old = NSRange(location: all.location, length: max(end.location, selection.location) - all.location)
        let new = NSRange(location: old.location, length: old.length + result.length - text.length)
        return Edit(range: old, replacement: result.substring(with: new), caret: caret)
    }

    /// Insert menu: the new block `id` in place of an empty line, or after the line or the table that the
    /// caret is in.
    /// `nil` in code and in the frontmatter.
    public static func insert(_ id: String, at caret: Int, in text: NSString, isWholeFile: Bool) -> Edit? {
        let line = Lines(text: text, at: caret).current
        guard !isInCodeOrFrontmatter(lineAt: line.location, of: text, isWholeFile: isWholeFile),
              !(isWholeFile && line.location == 0 && text.substring(with: line).hasPrefix("---")),
              !isFence(text.substring(with: line)) else { return nil }
        if text.substring(with: line).allSatisfy(\.isWhitespace) {
            return edit(choosing: id, in: text, command: NSRange(location: caret, length: 0))
        }
        let end = NSMaxRange(lastRow(ofTableAt: line.location, in: text) ?? line)
        let longer = text.replacingCharacters(in: NSRange(location: end, length: 0), with: "\n") as NSString
        guard let new = edit(choosing: id, in: longer, command: NSRange(location: end + 1, length: 0)) else { return nil }
        return Edit(range: NSRange(location: end, length: 0), replacement: "\n" + new.replacement, caret: new.caret)
    }

    private static func edit(choosing id: String, in text: NSString, command range: NSRange, isLast: Bool = true) -> Edit? {
        let lines = Lines(text: text, at: range.location)
        let line = lines.current
        var content = (text.substring(with: line) as NSString)
            .replacingCharacters(in: NSRange(location: range.location - line.location, length: range.length), with: "") as NSString
        var caret = range.location - line.location

        let indent = content.range(of: "^[ \\t]*", options: .regularExpression).length
        let mark = content.range(
            of: "^[ \\t]*(?:(?:#{1,6}|[-*+](?:[ \\t]+\\[[ xX]\\])?|\\d{1,9}[.)]|>)(?:[ \\t]+|$))*", options: .regularExpression).length
        let keepsIndent = id == "ul" || id == "ol"
        let lead = keepsIndent ? content.substring(to: indent) : ""
        let oldMark = content.substring(to: mark)
        content = content.substring(from: mark) as NSString
        caret = max(0, caret - mark)
        // The space before the `/` has done its work when no text comes after it.
        let hasCommand = range.length > 0
        let rest = hasCommand ? content.substring(from: caret).trimmingCharacters(in: .whitespaces) : content.substring(from: caret)
        let start = content.substring(to: caret)
        let kept = hasCommand && rest.isEmpty ? start.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) : start
        let body = kept + rest

        let prefix: String
        let kind: Kind
        switch id {
        case "p": (prefix, kind) = ("", .other)
        case "h1", "h2", "h3", "h4", "h5", "h6":
            (prefix, kind) = (String(repeating: "#", count: Int(id.dropFirst()) ?? 1) + " ", .other)
        case "ul": (prefix, kind) = (lines.mark(for: .bullets, indent: lead) + " ", .bullets)
        case "ol": (prefix, kind) = (lines.mark(for: .numbers, indent: lead) + " ", .numbers)
        case "blockquote": (prefix, kind) = ("> ", .quote)
        case "pre":
            let opening = lines.gapBefore(.other, indent: "") + "```\n"
            return Edit(range: line, replacement: opening + body + "\n```" + lines.gapAfter(.other, indent: ""),
                        caret: line.location + opening.utf16.count + kept.utf16.count)
        case "table":
            // The caret goes in the first cell of the row with the names of the columns.
            let above = body.isEmpty ? lines.gapBefore(.other, indent: "") : oldMark + body + "\n\n"
            let table = "|  |  |\n| --- | --- |\n|  |  |"
            return Edit(range: line, replacement: above + table + lines.gapAfter(.other, indent: ""),
                        caret: line.location + above.utf16.count + 2)
        case "hr":
            // Directly under a text, `---` would make that text a heading.
            let above = body.isEmpty ? lines.gapBefore(.other, indent: "") : oldMark + body + "\n\n"
            let replacement = above + "---\n\n"
            let isBeforeText = lines.next.map { Self.kind(of: $0) != .blank } ?? false
            return Edit(range: line, replacement: replacement + (isBeforeText ? "\n" : ""),
                        caret: line.location + replacement.utf16.count)
        default: return nil
        }

        let gap = lines.gapBefore(kind, indent: lead)
        let opening = gap + lead + prefix
        return Edit(
            range: line, replacement: opening + body + (isLast ? lines.gapAfter(kind, indent: lead) : ""),
            caret: line.location + opening.utf16.count + kept.utf16.count)
    }

    private static func isFence(_ line: String) -> Bool {
        line.range(of: "^\\s*(`{3,}|~{3,})", options: .regularExpression) != nil
    }

    /// How far a line's text is from the left, with a tab as four spaces.
    private static func width(ofIndent line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $1 == "\t" ? $0 + 4 : $0 + 1 }
    }

    private static func kind(of line: String) -> Kind {
        let line = line.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return .blank }
        if line.range(of: "^[-*+](\\s|$)", options: .regularExpression) != nil { return .bullets }
        if line.range(of: "^\\d{1,9}[.)](\\s|$)", options: .regularExpression) != nil { return .numbers }
        return line.hasPrefix(">") ? .quote : .other
    }

    /// The line of the command, with no line break, and the ones next to it.
    private struct Lines {
        let current: NSRange
        let previous: String?
        let next: String?
        private let text: NSString
        /// The current line with its line break.
        private let all: NSRange

        init(text: NSString, at location: Int) {
            self.text = text
            (all, current) = Self.line(of: text, at: location)
            previous = all.location > 0 ? text.substring(with: Self.line(of: text, at: all.location - 1).line) : nil
            next = NSMaxRange(all) < text.length ? text.substring(with: Self.line(of: text, at: NSMaxRange(all)).line) : nil
        }

        static func line(of text: NSString, at location: Int) -> (all: NSRange, line: NSRange) {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            return (NSRange(location: start, length: end - start), NSRange(location: start, length: contentsEnd - start))
        }

        /// The item before or after this one in the same list: the first line there that isn't empty and
        /// isn't inside an item.
        private func sibling(_ kind: Kind, indent: String, before: Bool) -> String? {
            let width = MarkdownSlashCommand.width(ofIndent: indent)
            var place = before ? all.location : NSMaxRange(all)
            while before ? place > 0 : place < text.length {
                let found = Self.line(of: text, at: before ? place - 1 : place)
                let line = text.substring(with: found.line)
                if MarkdownSlashCommand.kind(of: line) != .blank, MarkdownSlashCommand.width(ofIndent: line) <= width {
                    let isSibling = MarkdownSlashCommand.kind(of: line) == kind && MarkdownSlashCommand.width(ofIndent: line) == width
                    return isSibling ? line.trimmingCharacters(in: .whitespaces) : nil
                }
                place = before ? found.all.location : NSMaxRange(found.all)
            }
            return nil
        }

        /// The mark for a new item. Markdown ends a list where the mark changes, so it is the one that
        /// the list has already, with the next number.
        func mark(for kind: Kind, indent: String) -> String {
            let previous = sibling(kind, indent: indent, before: true)
            guard let item = previous ?? sibling(kind, indent: indent, before: false) else { return kind == .bullets ? "-" : "1." }
            if kind == .bullets { return String(item.prefix(1)) }
            let digits = item.prefix { $0.isNumber }
            let number = previous == nil ? 1 : (Int(digits) ?? 0) + 1
            return "\(number)\(item.dropFirst(digits.count).prefix(1))"
        }

        /// Two lines with no empty line between them are one block, but not two items or two quoted lines.
        func gapBefore(_ kind: Kind, indent: String) -> String {
            // Under the frontmatter or a line, everything is a new block.
            previous?.trimmingCharacters(in: .whitespaces) != "---" && isOneBlock(previous, kind, indent) ? "\n" : ""
        }

        func gapAfter(_ kind: Kind, indent: String) -> String {
            isOneBlock(next, kind, indent) ? "\n" : ""
        }

        private func isOneBlock(_ neighbor: String?, _ kind: Kind, _ indent: String) -> Bool {
            guard let neighbor else { return false }
            let other = MarkdownSlashCommand.kind(of: neighbor)
            if other == .blank { return false }
            let areItems = [other, kind].allSatisfy { $0 == .bullets || $0 == .numbers }
            let isNested = areItems && MarkdownSlashCommand.width(ofIndent: neighbor) != MarkdownSlashCommand.width(ofIndent: indent)
            return !(other == kind && kind != .other) && !isNested
        }
    }
}

extension Array where Element == WYSIWYGSlashMenuItem {
    /// The items for what was typed after `/`: titles that start with it first, then titles and other
    /// words that have a word which does. The same as `#matches` in `slash-menu.ts`.
    public func matching(_ query: String) -> [WYSIWYGSlashMenuItem] {
        func plain(_ text: String) -> String {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        }
        let wanted = plain(query)
        func hasWord(_ item: WYSIWYGSlashMenuItem) -> Bool {
            ([item.title] + item.keywords).map(plain).contains { text in
                text.replacingOccurrences(of: " ", with: "").hasPrefix(wanted)
                    || text.split(separator: " ").contains { $0.hasPrefix(wanted) }
            }
        }
        let first = filter { plain($0.title).hasPrefix(wanted) }
        return first + filter { item in !first.contains(item) && hasWord(item) }
    }
}
