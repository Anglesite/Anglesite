import Foundation

/// The block that lets Design Settings' Text size, Shadows and Page width choices reach a site
/// made before the template read those tokens (#2555).
///
/// Each site owns its copy of `src/styles/global.css`, and Anglesite never rewrites it, so a site
/// made before the size tokens were added has no rules that read them. Turning the choices on
/// appends one marked block to the end of the file and changes no line that is already there:
///
/// - a `:where(:root)` rule with the tokens the file doesn't declare yet. `:where()` gives it no
///   specificity, so the file's own top-level `:root` — where Design Settings and a `DESIGN.md`
///   import write the owner's choices — always wins, even though this block comes later;
/// - the rules that read the tokens: `html` line height, `body` text size, `main` width, the
///   skip link's and embed cards' shadows.
///
/// Each default is the value the site uses now: the one its last top-level `html`, `body`,
/// `main`, `.skip-link:focus` or `.embed-card` rule sets, so a theme pack's narrow column or an
/// owner's own text size is kept. The template's value is used only where no rule sets one. The
/// same value is the token's default and the rule's `var()` fallback, so the page looks the same
/// until the owner picks a size.
///
/// The heading sizes (`font-size-h1` to `font-size-h3`) are left out on purpose. The template had
/// no heading size rules before #2555, so any plain `h1 { font-size: … }` in an older site's file
/// is the owner's own, and a rule appended after it would quietly replace it. Design Settings has
/// no heading choices to offer in exchange.
public enum DesignSizeRules {
    /// The text that starts the block's first comment, which also marks a file that has it.
    public static let marker = "Anglesite: text size, shadows and page width (#2555)."

    /// The tokens the block declares, with the template's defaults, in the order written.
    static let tokens: [(name: String, value: String)] = [
        ("font-size-body", "1rem"),
        ("line-height-body", "1.6"),
        ("shadow-sm", "none"),
        ("shadow-md", "none"),
        ("content-width", "72rem"),
    ]

    /// The rules that read the tokens, as in the template's own `global.css`, with the template's
    /// fallbacks.
    static let rules: [(selector: String, property: String, token: String, fallback: String)] = [
        ("html", "line-height", "line-height-body", "1.6"),
        ("body", "font-size", "font-size-body", "1rem"),
        ("main", "max-width", "content-width", "72rem"),
        (".skip-link:focus", "box-shadow", "shadow-sm", "none"),
        (".embed-card", "box-shadow", "shadow-md", "none"),
    ]

    /// `true` when `css` has the block, whole or in part.
    public static func hasBlock(_ css: String) -> Bool {
        css.contains(marker)
    }

    /// `css` with the block appended, or `nil` when there is nothing to add: the file already has
    /// rules that read the text size, page width and card shadow.
    ///
    /// The block leaves out each token the file already declares, in its top-level `:root` or in
    /// an earlier block's `:where(:root)`, and each rule whose token the file already reads. So
    /// when part of an earlier block was deleted, only the missing parts are added back, in a
    /// second marked block. It uses the file's line endings.
    ///
    /// - Parameter css: The site's `global.css`.
    /// - Returns: The new text, which starts with `css` unchanged.
    public static func appending(to css: String) -> String? {
        guard !DesignSettingsModel.readsSizeTokens(css) else { return nil }
        let declared = declaredVars(in: css)
        let current = currentValues(in: css)
        let missingTokens = tokens.filter { declared[$0.name] == nil }
        let missingRules = rules.filter { !css.contains("var(--\($0.token)") }
        guard !missingTokens.isEmpty || !missingRules.isEmpty else { return nil }

        var lines: [String]
        if hasBlock(css) {
            lines = [
                "/* \(marker)",
                "   Design Settings added back the parts of its block above that were missing. */",
            ]
        } else {
            lines = [
                "/* \(marker)",
                "   Design Settings added this block so its Text size, Shadows and Page width choices",
                "   reach this site, which was made before the template read them. The values here are",
                "   the ones this file used before. A size you pick is written at the top of this file",
                "   and wins over them. To turn the choices off, delete this block through its closing",
                "   comment. */",
            ]
        }
        if !missingTokens.isEmpty {
            lines.append(":where(:root) {")
            lines += missingTokens.map { "  --\($0.name): \(current[$0.name] ?? $0.value);" }
            lines.append("}")
        }
        for rule in missingRules {
            let fallback = current[rule.token] ?? rule.fallback
            lines += ["", "\(rule.selector) {", "  \(rule.property): var(--\(rule.token), \(fallback));", "}"]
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

    /// The value each size token's rule has in `css` now, by token: what the last top-level rule
    /// for its selector sets its property to. A value that reads the token itself
    /// (`var(--content-width, 48rem)`) counts as its fallback. Tokens no rule sets are left out.
    static func currentValues(in css: String) -> [String: String] {
        var values: [String: String] = [:]
        for rule in topLevelRules(in: css) {
            for sizeRule in rules where rule.selectors.contains(sizeRule.selector) {
                guard let declared = rule.declarations.last(where: { $0.property == sizeRule.property }) else { continue }
                values[sizeRule.token] = ownFallback(of: sizeRule.token, in: declared.value) ?? declared.value
            }
        }
        // A value that only read the token, with no fallback, gives nothing to keep.
        return values.filter { !$0.value.isEmpty }
    }

    /// The custom properties the file's top-level `:where(:root)` rules declare — the block's
    /// defaults, which ``DesignApplyService`` leaves out when it reads `:root` — by name without
    /// `--`. A later rule wins.
    ///
    /// - Parameter css: The site's `global.css`.
    /// - Returns: The declared values, as written.
    public static func blockVars(in css: String) -> [String: String] {
        var vars: [String: String] = [:]
        for rule in topLevelRules(in: css) where rule.selectors.contains(":where(:root)") {
            for declaration in rule.declarations where declaration.property.hasPrefix("--") {
                vars[String(declaration.property.dropFirst(2))] = declaration.value
            }
        }
        return vars
    }

    /// The tokens `css` declares at the top level: its `:root`, then the block's `:where(:root)`
    /// for any `:root` lacks, as the cascade has it.
    static func declaredVars(in css: String) -> [String: String] {
        DesignApplyService.rootVars(in: css).merging(blockVars(in: css)) { root, _ in root }
    }

    /// `value` with a plain `var(--name)` or `var(--name, fallback)` replaced by what it stands
    /// for: the token's value in the file's top-level `:root` (or a `:where(:root)` block), else
    /// the fallback. Anything else, or a name the file doesn't declare and gives no fallback for,
    /// comes back as it is.
    ///
    /// The pickers compare a token with their choices, so `var(--ap-measure)` has to become the
    /// `48rem` it means.
    static func resolved(_ value: String, in css: String) -> String {
        let declared = declaredVars(in: css)
        var current = value
        // A few steps at most, so a token that reads itself can't loop.
        for _ in 0..<5 {
            guard let reference = varReference(current) else { break }
            if let next = declared[reference.name] {
                current = next
            } else if let fallback = reference.fallback {
                current = fallback
            } else {
                break
            }
        }
        return current
    }

    /// The name and fallback of a value that is one `var()` and nothing else.
    private static func varReference(_ value: String) -> (name: String, fallback: String?)? {
        let pattern = #"^var\(\s*--([A-Za-z0-9_-]+)\s*(?:,\s*([\s\S]*?))?\s*\)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let nameRange = Range(match.range(at: 1), in: value) else { return nil }
        let fallback = Range(match.range(at: 2), in: value).map { String(value[$0]) }
        return (String(value[nameRange]), fallback?.isEmpty == true ? nil : fallback)
    }

    /// The fallback of `value` when it reads `token` itself — `""` when it has none — or `nil`
    /// when it is anything else.
    private static func ownFallback(of token: String, in value: String) -> String? {
        guard let reference = varReference(value), reference.name == token else { return nil }
        return reference.fallback ?? ""
    }

    /// One top-level style rule: its selectors, and its own declarations (not those of rules
    /// nested in it), in order.
    struct Rule {
        /// The selectors, each with its whitespace collapsed.
        var selectors: [String]
        /// `property: value` pairs; the property in lower case, `!important` dropped.
        var declarations: [(property: String, value: String)]
    }

    /// The style rules at the top level of `css`, in order, comments removed. At-rules such as
    /// `@media`, and what they hold, are left out: the block is appended at the top level, so the
    /// top-level rules are what it would override.
    static func topLevelRules(in css: String) -> [Rule] {
        let stripped = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        var result: [Rule] = []
        var depth = 0
        var preludeStart = stripped.startIndex
        var prelude = ""
        var bodyStart: String.Index?
        var index = stripped.startIndex
        while index < stripped.endIndex {
            let character = stripped[index]
            let next = stripped.index(after: index)
            if character == "{" {
                if depth == 0 {
                    prelude = String(stripped[preludeStart..<index])
                    bodyStart = next
                }
                depth += 1
            } else if character == "}" {
                if depth > 0 { depth -= 1 }
                if depth == 0 {
                    let selectorText = prelude.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let start = bodyStart, !selectorText.hasPrefix("@") {
                        result.append(Rule(
                            selectors: selectorText.split(separator: ",").map { collapsed(String($0)) },
                            declarations: declarations(in: String(stripped[start..<index]))))
                    }
                    bodyStart = nil
                    prelude = ""
                    preludeStart = next
                }
            } else if character == ";", depth == 0 {
                // The end of a statement such as `@import url(…);`.
                preludeStart = next
            }
            index = next
        }
        return result
    }

    /// The declarations directly in a rule's body, skipping any rules nested in it.
    private static func declarations(in body: String) -> [(property: String, value: String)] {
        var result: [(property: String, value: String)] = []
        var depth = 0
        var current = ""
        func flush() {
            let parts = current.split(separator: ":", maxSplits: 1)
            current = ""
            guard parts.count == 2 else { return }
            let property = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if let important = value.range(of: #"\s*!\s*important$"#, options: [.regularExpression, .caseInsensitive]) {
                value = String(value[..<important.lowerBound])
            }
            guard !property.isEmpty, !value.isEmpty else { return }
            result.append((property, collapsed(value)))
        }
        for character in body {
            if character == "{" {
                // What came before was a nested rule's selector, not a declaration.
                if depth == 0 { current = "" }
                depth += 1
            } else if character == "}" {
                if depth > 0 { depth -= 1 }
                if depth == 0 { current = "" }
            } else if depth == 0 {
                if character == ";" { flush() } else { current.append(character) }
            }
        }
        if depth == 0 { flush() }
        return result
    }

    /// `text` trimmed, with each run of whitespace (line breaks included) made one space.
    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
