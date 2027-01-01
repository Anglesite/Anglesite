import Foundation

/// A formula in a post: Insert ▸ Equation… in the Markdown editor. Markdown has no mark for one, so the
/// post has the `<math>` element that a page has, on one line, which Markdown keeps as it is
/// (https://spec.commonmark.org/0.31.2/#raw-html). This finds the formula at the selection, or the place
/// for a new one, and makes the change.
///
/// Markdown still reads the text between the tags, so a `*` there is written as `&#42;`.
///
/// Positions are UTF-16, as in `NSTextView`.
public struct MarkdownFormula: Equatable, Sendable {
    /// The `<math>` element to change, as HTML has it, or `nil` for a new one.
    public let source: String?
    /// Whether a new one gets a paragraph of its own, and isn't in a line of text.
    public let isAlone: Bool
    /// The formula, or the selection, which a new one takes the place of.
    public let range: NSRange
    /// What the change replaces with a new paragraph in it, and the line breaks around that.
    private var replaced: NSRange
    private var before = ""
    private var after = ""

    /// - Parameters:
    ///   - text: The post.
    ///   - selection: A new formula takes its place.
    ///   - isWholeFile: Whether the text has its frontmatter, and isn't only the body of a file.
    /// - Returns: `nil` where there is no place for a formula: in code, in the frontmatter, in a tag or in an
    ///   address, and with more than a line selected.
    public init?(in text: NSString, selection: NSRange, isWholeFile: Bool) {
        guard selection.location != NSNotFound, NSMaxRange(selection) <= text.length else { return nil }
        func isText(_ line: NSRange) -> Bool {
            !MarkdownSlashCommand.isInCodeOrFrontmatter(lineAt: line.location, of: text, isWholeFile: isWholeFile)
                && !(isWholeFile && line.location == 0 && text.substring(with: line).hasPrefix("---"))
                && !MarkdownSlashCommand.isFence(text.substring(with: line))
        }
        for found in Self.formulas(in: text, isMarkdown: true) {
            let isInside = selection.location > found.location && selection.location < NSMaxRange(found)
            guard isInside || NSIntersectionRange(selection, found).length > 0 else { continue }
            guard NSMaxRange(selection) <= NSMaxRange(found), selection.location >= found.location,
                  isText(text.lineRange(for: NSRange(location: found.location, length: 0))) else { return nil }
            source = Self.unescaped(text.substring(with: found))
            isAlone = false
            range = found
            replaced = found
            return
        }

        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let content = text.substring(with: line).trimmingCharacters(in: .newlines) as NSString
        guard NSMaxRange(selection) <= line.location + content.length, isText(line) else { return nil }
        source = nil
        range = selection
        replaced = selection
        let inLine = NSRange(location: selection.location - line.location, length: selection.length)
        let isMarks = content.range(of: Self.lineOfMarks, options: .regularExpression).location != NSNotFound
        isAlone = isMarks || content.replacingCharacters(in: inLine, with: "").allSatisfy(\.isWhitespace)
        if isAlone {
            // After a line of marks, in place of an empty one.
            let old = isMarks ? NSRange(location: selection.location, length: 0) : selection
            let rest = text.replacingCharacters(in: old, with: "") as NSString
            guard let edit = MarkdownSlashCommand.insert("p", at: old.location, in: rest, isWholeFile: isWholeFile) else { return nil }
            let new = edit.replacement as NSString
            replaced = NSRange(location: edit.range.location, length: edit.range.length + old.length)
            before = new.substring(to: edit.caret - edit.range.location)
            after = new.substring(from: edit.caret - edit.range.location)
        } else {
            let before = content.substring(to: inLine.location)
            guard before.filter({ $0 == "`" }).count.isMultiple(of: 2),
                  before.range(of: #"(<[A-Za-z/!][^>]*|\]\([^)]*|!\[[^\]]*)$"#, options: .regularExpression) == nil else { return nil }
        }
    }

    /// The change that puts `mathML` in the post. The caret goes after it.
    public func edit(_ mathML: String) -> MarkdownSlashCommand.Edit {
        let formula = before + Self.escaped(mathML)
        return .init(range: replaced, replacement: formula + after, caret: replaced.location + formula.utf16.count)
    }

    /// The change that takes the selected formula or text out of the post.
    public var removal: MarkdownSlashCommand.Edit {
        .init(range: range, replacement: "", caret: range.location)
    }

    // MARK: - The text as others read it

    /// `text` with the LaTeX of each formula in its place, between two dollar signs, for a place that gets no
    /// MathML, such as a follower's server. It is still Markdown: the marks in the LaTeX have a `\` before
    /// them. Code stays as it is.
    static func withLaTeX(_ text: String) -> String {
        replacing(in: text, isMarkdown: true) {
            MathFormula.words(of: $0).replacingOccurrences(of: #"([\\`*_{}\[\]<>~|])"#, with: #"\\$1"#, options: .regularExpression)
        }
    }

    /// `text` with each formula changed by `change`.
    static func replacing(in text: String, isMarkdown: Bool, with change: (String) -> String) -> String {
        guard text.contains("<math") else { return text }
        let whole = text as NSString
        var result = ""
        var end = 0
        for formula in formulas(in: whole, isMarkdown: isMarkdown) {
            result += whole.substring(with: NSRange(location: end, length: formula.location - end))
            result += change(unescaped(whole.substring(with: formula)))
            end = NSMaxRange(formula)
        }
        return result + whole.substring(from: end)
    }

    private static func formulas(in text: NSString, isMarkdown: Bool) -> [NSRange] {
        let pattern = isMarkdown ? codeOrFormula : commentOrFormula
        return pattern.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .map { $0.range(at: 1) }.filter { $0.location != NSNotFound }
    }

    // MARK: - Patterns

    private static let formula = #"<!--.*?-->|(<math\b[^>]*>.*?</math\s*>)"#
    private static let commentOrFormula = pattern("(?s)\(formula)")
    private static let codeOrFormula = pattern("(?s)\\\\.|```.*?```|~~~.*?~~~|`[^`\\n]*`|\(formula)")
    /// A line across the page, the line under the names of a table's columns, or the line under a heading.
    private static let lineOfMarks =
        #"^[ \t]*(?:([-*_])[ \t]*(?:\1[ \t]*){2,}|=+[ \t]*|\|[ \t]*:?-+:?[ \t]*\|?[ \t]*|\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)+\|?[ \t]*)$"#

    private static func pattern(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern) } catch { preconditionFailure("\(pattern): \(error)") }
    }

    /// The formula on one line, with each character that is a mark in Markdown as a character reference. A `\`
    /// before it would stay in an attribute.
    private static func escaped(_ mathML: String) -> String {
        mathML.replacingOccurrences(of: #"\s*[\r\n]\s*"#, with: " ", options: .regularExpression)
            .reduce(into: "") { escaped, character in
                guard #"\`*_[]~|"#.contains(character), let code = character.asciiValue else { return escaped.append(character) }
                escaped += "&#\(code);"
            }
    }

    /// A formula that the owner wrote, with Markdown's `\*` as a character reference too.
    private static func unescaped(_ source: String) -> String {
        guard source.contains("\\") else { return source }
        return source.replacing(#/\\([!-\/:-@\[-`\{-~])/#) { "&#\($0.output.1.first?.asciiValue ?? 92);" }
    }
}
