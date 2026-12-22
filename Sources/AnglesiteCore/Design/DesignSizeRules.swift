import Foundation

/// The block that lets Design Settings' Text size, Shadows and Page width choices reach a site
/// made before the template read those tokens (#2555).
///
/// Each site owns its copy of `src/styles/global.css`, and Anglesite never rewrites it, so a site
/// made before the size tokens were added has no rules that read them. Turning the choices on
/// appends one marked block to the end of the file and changes no line that is already there:
///
/// - a `:where(:root)` rule with the tokens the file doesn't declare yet, at their template
///   defaults. `:where()` gives it no specificity, so the file's own top-level `:root` — where
///   Design Settings and a `DESIGN.md` import write the owner's choices — always wins, even
///   though this block comes later in the file;
/// - the rules that read the tokens, each with the template default as its `var()` fallback:
///   `html` line height, `body` text size, `main` width, the skip link's and embed cards'
///   shadows.
///
/// The heading sizes (`font-size-h1` to `font-size-h3`) are left out on purpose. The template had
/// no heading size rules before #2555, so any plain `h1 { font-size: … }` in an older site's file
/// is the owner's own, and a rule appended after it would quietly replace it. Design Settings has
/// no heading choices to offer in exchange.
public enum DesignSizeRules {
    /// The text of the block's first comment, which also marks a file that already has the block.
    public static let marker = "Anglesite: text size, shadows and page width (#2555)."

    /// The tokens the block declares, with the template's defaults, in the order written.
    static let tokens: [(name: String, value: String)] = [
        ("font-size-body", "1rem"),
        ("line-height-body", "1.6"),
        ("shadow-sm", "none"),
        ("shadow-md", "none"),
        ("content-width", "72rem"),
    ]

    /// The rules that read the tokens, as in the template's own `global.css`.
    static let rules: [(selector: String, property: String, token: String, fallback: String)] = [
        ("html", "line-height", "line-height-body", "1.6"),
        ("body", "font-size", "font-size-body", "1rem"),
        ("main", "max-width", "content-width", "72rem"),
        (".skip-link:focus", "box-shadow", "shadow-sm", "none"),
        (".embed-card", "box-shadow", "shadow-md", "none"),
    ]

    /// `true` when `css` already has the block, whole or in part.
    public static func hasBlock(_ css: String) -> Bool {
        css.contains(marker)
    }

    /// `css` with the block appended, or `nil` when there is nothing to add: the file already has
    /// the block, or already has rules that read the text size, page width and card shadow.
    ///
    /// The block leaves out each token the file's top-level `:root` already declares, and each
    /// rule whose token the file already reads. It uses the file's line endings.
    ///
    /// - Parameter css: The site's `global.css`.
    /// - Returns: The new text, which starts with `css` unchanged.
    public static func appending(to css: String) -> String? {
        guard !hasBlock(css), !DesignSettingsModel.readsSizeTokens(css) else { return nil }
        let declared = DesignApplyService.rootVars(in: css)
        let missingTokens = tokens.filter { declared[$0.name] == nil }
        let missingRules = rules.filter { !css.contains("var(--\($0.token)") }

        var lines = [
            "/* \(marker)",
            "   Design Settings added this block so its Text size, Shadows and Page width choices",
            "   reach this site, which was made before the template read them. The values here are",
            "   the template's defaults. A size you pick is written at the top of this file and wins",
            "   over them. To turn the choices off, delete this block through its closing comment. */",
        ]
        if !missingTokens.isEmpty {
            lines.append(":where(:root) {")
            lines += missingTokens.map { "  --\($0.name): \($0.value);" }
            lines.append("}")
        }
        for rule in missingRules {
            lines += ["", "\(rule.selector) {", "  \(rule.property): var(--\(rule.token), \(rule.fallback));", "}"]
        }
        lines.append("/* End of Anglesite: text size, shadows and page width. */")

        // Compare bytes, not Characters: "\r\n" is one Character in Swift.
        let newline = css.utf8.contains(UInt8(ascii: "\r")) ? "\r\n" : "\n"
        var result = css
        if !css.isEmpty {
            if css.utf8.last != UInt8(ascii: "\n") { result += newline }
            result += newline
        }
        result += lines.joined(separator: newline) + newline
        return result
    }
}
