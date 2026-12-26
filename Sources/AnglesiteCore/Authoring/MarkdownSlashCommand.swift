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
    /// frontmatter.
    public init?(in text: NSString, caret: Int) {
        guard caret > 0, caret <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: caret - line.location))
        // First, because this runs at each key, and the check for code reads all of the text before.
        guard let slash = before.range(of: "(?<!\\S)/[^\\s/]*$", options: .regularExpression) else { return nil }
        let command = before[slash]
        let length = command.utf16.count
        guard before.filter({ $0 == "`" }).count.isMultiple(of: 2),
              !Self.isInCodeOrFrontmatter(lineAt: line.location, of: text) else { return nil }
        query = String(command.dropFirst())
        range = NSRange(location: caret - length, length: length)
    }

    private static func isInCodeOrFrontmatter(lineAt location: Int, of text: NSString) -> Bool {
        var fence: String?
        var isFrontmatter = false
        var start = 0
        while start < location {
            let range = text.lineRange(for: NSRange(location: start, length: 0))
            let line = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            if isFrontmatter {
                isFrontmatter = line != "---"
            } else if start == 0, line == "---" {
                isFrontmatter = true
            } else if let open = fence {
                if line.hasPrefix(open), line.allSatisfy({ $0 == open.first }) { fence = nil }
            } else if let match = line.range(of: "^(`{3,}|~{3,})", options: .regularExpression) {
                fence = String(line[match])
            }
            start = NSMaxRange(range)
        }
        return isFrontmatter || fence != nil
    }

    // MARK: - The change

    private enum Kind { case bullets, numbers, quote, blank, other }

    /// What the choice of the block `id` (`WYSIWYGSlashMenuItem.id`) does. The line becomes that block,
    /// with the text that is in it. A line across the page goes after the text. `nil` for a block that
    /// Markdown has no mark for.
    public func edit(choosing id: String, in text: NSString) -> Edit? {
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
        let rest = content.substring(from: caret).trimmingCharacters(in: .whitespaces)
        let start = content.substring(to: caret)
        let kept = rest.isEmpty || start.isEmpty ? start.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) : start
        let body = kept + rest

        let prefix: String
        let kind: Kind
        switch id {
        case "p": (prefix, kind) = ("", .other)
        case "h2": (prefix, kind) = ("## ", .other)
        case "h3": (prefix, kind) = ("### ", .other)
        case "ul": (prefix, kind) = ("- ", .bullets)
        case "ol": (prefix, kind) = ("\(lines.numberBefore.map { $0 + 1 } ?? 1). ", .numbers)
        case "blockquote": (prefix, kind) = ("> ", .quote)
        case "hr":
            // Directly under a text, `---` would make that text a heading.
            let above = body.isEmpty ? lines.gapBefore(.other) : oldMark + body + "\n\n"
            let replacement = above + "---\n\n"
            let isBeforeText = lines.next.map { Self.kind(of: $0) != .blank } ?? false
            return Edit(range: line, replacement: replacement + (isBeforeText ? "\n" : ""),
                        caret: line.location + replacement.utf16.count)
        default: return nil
        }

        let gap = lines.gapBefore(kind)
        let opening = gap + lead + prefix
        return Edit(
            range: line, replacement: opening + body + lines.gapAfter(kind),
            caret: line.location + opening.utf16.count + kept.utf16.count)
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
        var current: NSRange
        var previous: String?
        var next: String?

        init(text: NSString, at location: Int) {
            func content(_ location: Int) -> (all: NSRange, line: NSRange) {
                var start = 0, end = 0, contentsEnd = 0
                text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
                return (NSRange(location: start, length: end - start), NSRange(location: start, length: contentsEnd - start))
            }
            let (all, line) = content(location)
            current = line
            if all.location > 0 { previous = text.substring(with: content(all.location - 1).line) }
            if NSMaxRange(all) < text.length { next = text.substring(with: content(NSMaxRange(all)).line) }
        }

        /// Two lines with no empty line between them are one block, but not two items or two quoted lines.
        func gapBefore(_ kind: Kind) -> String {
            // Under the frontmatter or a line, everything is a new block.
            previous?.trimmingCharacters(in: .whitespaces) != "---" && isOneBlock(previous, kind) ? "\n" : ""
        }

        func gapAfter(_ kind: Kind) -> String {
            isOneBlock(next, kind) ? "\n" : ""
        }

        private func isOneBlock(_ neighbor: String?, _ kind: Kind) -> Bool {
            guard let neighbor else { return false }
            let other = MarkdownSlashCommand.kind(of: neighbor)
            if other == .blank { return false }
            let areItems = [other, kind].allSatisfy { $0 == .bullets || $0 == .numbers }
            let isNested = areItems && neighbor.first?.isWhitespace == true
            return !(other == kind && kind != .other) && !isNested
        }

        /// The number of the item just before, for the next one.
        var numberBefore: Int? {
            guard let previous, let digits = previous.range(of: "^\\s*\\d{1,9}(?=[.)]\\s)", options: .regularExpression) else { return nil }
            return Int(previous[digits].trimmingCharacters(in: .whitespaces))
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
