import Foundation

/// Rewrites a page/post's *title* in place — frontmatter `title:` for markdown-family files,
/// the first `title="…"`, `title='…'` or `title={"…"}` attribute for `.astro`/`.html`. Pure and I/O-free so the
/// transform is fully unit-testable; `NavigatorRenameService` owns the disk + git side.
///
/// `.astro` files use a JavaScript component script between `---` fences (NOT YAML), so we never
/// write YAML frontmatter there — the title lives in the layout invocation's `title=` prop.
public enum PageTitleEditor {
    /// Why a rewrite produced no output. Both cases are user-recoverable, so callers surface
    /// them as validation feedback rather than failures.
    public enum RewriteError: Error, Equatable {
        /// The new title was empty (or whitespace-only) after trimming — writing it would
        /// leave the page untitled.
        case emptyTitle
        /// The file has no recognized place to put a title: an extension outside the
        /// markdown/attribute families, or an `.astro`/`.html` file with no existing
        /// `title="…"` attribute to replace (we never invent one — there's no way to know
        /// which element should carry it).
        case noEditableLocation
    }

    private static let markdownExts: Set<String> = ["md", "mdx", "mdoc", "markdown"]
    private static let attributeExts: Set<String> = ["astro", "html"]

    /// Returns `contents` with its title replaced by `newTitle` (trimmed), or a
    /// ``RewriteError`` explaining why nothing could be written. The strategy is picked by
    /// `fileExtension` alone — markdown-family files get frontmatter surgery (inserting a
    /// block if none exists), `.astro`/`.html` get their first `title=` attribute replaced —
    /// so callers don't need to sniff the contents. Returns `Result` rather than throwing so
    /// the pure transform composes cleanly in tests and in the rename service's flow.
    public static func rewrite(
        contents: String,
        fileExtension: String,
        newTitle: String
    ) -> Result<String, RewriteError> {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyTitle) }

        let ext = fileExtension.lowercased()
        if markdownExts.contains(ext) { return .success(rewriteMarkdown(contents, title: trimmed)) }
        if attributeExts.contains(ext) { return rewriteAttribute(contents, isAstro: ext == "astro", title: trimmed) }
        // Unknown extension: nowhere defined to write a title.
        return .failure(.noEditableLocation)
    }

    // MARK: - Markdown frontmatter

    /// Replace the `title:` line inside a leading `---` block, insert one if the block lacks it,
    /// or synthesize a block at the top of the file. Fence detection, key matching, and scalar
    /// quoting delegate to `Frontmatter`'s helpers; only the line-level splice — which preserves
    /// the file's existing formatting — lives here.
    private static func rewriteMarkdown(_ contents: String, title: String) -> String {
        func yaml(_ key: String) -> String { "\(key): \(Frontmatter.doubleQuoted(title))" }

        // Work in LF internally so the line logic is newline-agnostic, then restore CRLF on output
        // if the source used it. (A trailing `\r` left on each split line would make `lines[0]`
        // `"---\r"`, so the closing `---` fence is never found and a duplicate block gets prepended.)
        let usesCRLF = contents.contains("\r\n")
        let normalized = usesCRLF ? contents.replacingOccurrences(of: "\r\n", with: "\n") : contents
        func finish(_ s: String) -> String {
            usesCRLF ? s.replacingOccurrences(of: "\n", with: "\r\n") : s
        }

        var lines = normalized.components(separatedBy: "\n")
        // No leading fence, or an unterminated (malformed) one — prepend a fresh block.
        guard let open = Frontmatter.openingFenceIndex(of: lines), let close = Frontmatter.closingFenceIndex(of: lines) else {
            return finish("---\n\(yaml("title"))\n---\n\n\(normalized)")
        }

        // Look for the top-level key that `ContentScanner` shows as the title: `title:`, else a
        // person's or a recipe's `name:`. The canonical key reader makes sure that the editor only
        // rewrites a line `Frontmatter.parse` reads too.
        let keyLines = (open + 1..<close).compactMap { index in Frontmatter.splitKeyValue(lines[index]).map { (index, $0.key) } }
        let found = ["title", "name", "itemReviewed"].lazy
            .compactMap { key in keyLines.first { $0.1 == key } }.first
        if let (titleIdx, key) = found {
            // A title over several lines goes with all of them.
            let raw = Frontmatter.splitKeyValue(lines[titleIdx])?.value ?? ""
            let rest = Frontmatter.continuation(of: raw, in: lines[(titleIdx + 1)..<close])
            lines.replaceSubrange(titleIdx...(titleIdx + rest.count), with: [yaml(key)])
        } else {
            lines.insert(yaml("title"), at: open + 1)
        }
        return finish(lines.joined(separator: "\n"))
    }

    // MARK: - Attribute (astro / html)

    /// The first `title` attribute: its place, its text, and the quote around it. An `.astro` page can
    /// have it as `title={"…"}`, which `ContentScaffold.componentProp` writes.
    struct TitleAttribute {
        let range: Range<String.Index>
        /// The text between the quotes as it is in the file, or the expression's own string.
        let text: String
        /// `nil` for an expression.
        let quote: Character?
    }

    static func titleAttribute(in contents: String) -> TitleAttribute? {
        let regex = #/\btitle\s*=\s*(?:"([^"]*)"|'([^']*)'|\{\s*("(?:[^"\\]|\\.)*")\s*\})/#.matchingSemantics(.unicodeScalar)
        guard let match = contents.firstMatch(of: regex) else { return nil }
        if let text = match.output.1 { return TitleAttribute(range: match.range, text: String(text), quote: "\"") }
        if let text = match.output.2 { return TitleAttribute(range: match.range, text: String(text), quote: "'") }
        let string = match.output.3.map(String.init) ?? "\"\""
        let text = (try? JSONDecoder().decode(String.self, from: Data(string.utf8))) ?? String(string.dropFirst().dropLast())
        return TitleAttribute(range: match.range, text: text, quote: nil)
    }

    private static func rewriteAttribute(_ contents: String, isAstro: Bool, title: String) -> Result<String, RewriteError> {
        guard let old = titleAttribute(in: contents) else { return .failure(.noEditableLocation) }
        let quote = old.quote ?? "\""
        // Astro gives a component the characters between the quotes as they are, so there an entity
        // would show on the page.
        let new = isAstro
            ? ContentScaffold.componentProp("title", title, quote: quote)
            : "title=\(quote)\(attrEscaped(title, delimiter: quote))\(quote)"
        return .success(contents.replacingCharacters(in: old.range, with: new))
    }

    /// HTML-attribute-escape: always `&` and `<`/`>`, plus the active quote delimiter.
    private static func attrEscaped(_ s: String, delimiter: Character) -> String {
        var out = s.replacingOccurrences(of: "&", with: "&amp;")
                   .replacingOccurrences(of: "<", with: "&lt;")
                   .replacingOccurrences(of: ">", with: "&gt;")
        out = delimiter == "\""
            ? out.replacingOccurrences(of: "\"", with: "&quot;")
            : out.replacingOccurrences(of: "'", with: "&#39;")
        return out
    }
}
