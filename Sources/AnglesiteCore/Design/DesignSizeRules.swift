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
/// A `font` shorthand counts as setting `font-size` and `line-height`: the size (and the line
/// height after `/`, or `normal` when there is none) is read from it, so `font: 18px/1.7 Georgia`
/// keeps 18px text. Whichever of `font` and the longhand comes last wins, as in the cascade.
///
/// A rule is left out of the block, with its token, when adding it could change the page
/// (`heldBackTokens(in:)`):
///
/// - the file also sets the property on the same selector inside an at-rule — `@media`,
///   `@supports`, `@container`, `@layer` and the like, top-level or nested in the rule itself.
///   Those add no specificity, and unlayered rules beat layered ones, so a top-level rule
///   appended after them would override them where they apply;
/// - the value the page uses now comes from a `font` shorthand whose size or line height can't be
///   read (`font: inherit`, a system font such as `menu`, anything with `var()`).
///
/// The block's comment names each rule it left out. Nothing reads that token, so Design
/// Settings' choice for it has no effect on that site; the page keeps the owner's own values.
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

    /// Why the block leaves a rule, and its token, out (`heldBackTokens(in:)`).
    enum HoldBack: Equatable, Sendable {
        /// The file also sets the property on the same selector inside an at-rule (`@media`,
        /// `@supports`, `@container`, `@layer`, …), which a rule appended at the top level would
        /// override.
        case conditional
        /// The value the page uses now comes from a `font` shorthand whose size or line height
        /// can't be read.
        case unreadableShorthand
    }

    /// `css` with the block appended, or `nil` when there is nothing to add: the file already has
    /// rules that read the text size, page width and card shadow, or every rule it lacks is one
    /// that `heldBackTokens(in:)` leaves out.
    ///
    /// The block leaves out each token the file already declares, in its top-level `:root` or in
    /// an earlier block's `:where(:root)`, and each rule whose token the file already reads. So
    /// when part of an earlier block was deleted, only the missing parts are added back, in a
    /// second marked block. A rule that could change the page is left out with its token, and the
    /// block's comment says so. It uses the file's line endings.
    ///
    /// - Parameter css: The site's `global.css`.
    /// - Returns: The new text, which starts with `css` unchanged.
    public static func appending(to css: String) -> String? {
        guard !DesignSettingsModel.readsSizeTokens(css) else { return nil }
        let declared = declaredVars(in: css)
        let current = currentValues(in: css)
        let unread = rules.filter { !css.contains("var(--\($0.token)") }
        let allHeldBack = heldBackTokens(in: css)
        // Only a rule the block would add can be held back.
        let heldBack = unread.compactMap { rule in allHeldBack[rule.token].map { (rule: rule, reason: $0) } }
        let missingRules = unread.filter { allHeldBack[$0.token] == nil }
        let missingTokens = tokens.filter { token in
            declared[token.name] == nil && !heldBack.contains { $0.rule.token == token.name }
        }
        guard !missingTokens.isEmpty || !missingRules.isEmpty else { return nil }

        var lines: [String]
        if hasBlock(css) {
            lines = [
                "/* \(marker)",
                "   Design Settings added back the parts of its block above that were missing.",
            ]
        } else {
            lines = [
                "/* \(marker)",
                "   Design Settings added this block so its Text size, Shadows and Page width choices",
                "   reach this site, which was made before the template read them. The values here are",
                "   the ones this file used before. A size you pick is written at the top of this file",
                "   and wins over them. To turn the choices off, delete this block through its closing",
                "   comment.",
            ]
        }
        for item in heldBack {
            let what = "\(item.rule.selector) \(item.rule.property)"
            switch item.reason {
            case .conditional:
                lines.append("   Left out: \(what), which an @media, @supports, @container or @layer rule")
                lines.append("   in this file also sets. A rule here would override it, so Design Settings doesn't offer that choice.")
            case .unreadableShorthand:
                lines.append("   Left out: \(what), which this file sets with a font shorthand Anglesite can't")
                lines.append("   read. A rule here could change it, so Design Settings doesn't offer that choice.")
            }
        }
        lines[lines.count - 1] += " */"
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

    /// The tokens whose rule the block would leave out of `css`, and why, by token. The block
    /// checks only the rules it would add, but this lists every rule that matches.
    ///
    /// A rule is held back when the file also sets its property (or, for `font-size` and
    /// `line-height`, the `font` shorthand) on the same selector inside an at-rule — top-level,
    /// like `@media (…) { body { … } }`, or nested in the rule, like `body { @media (…) { … } }`
    /// — or when the value the page uses now comes from a `font` shorthand that can't be read.
    static func heldBackTokens(in css: String) -> [String: HoldBack] {
        let conditional = conditionalDeclarations(in: css)
        let unreadable = scan(css).unreadable
        var result: [String: HoldBack] = [:]
        for rule in rules {
            let properties = settingProperties(rule.property)
            if conditional.contains(where: { $0.selectors.contains(rule.selector) && properties.contains($0.property) }) {
                result[rule.token] = .conditional
            } else if unreadable.contains(rule.token) {
                result[rule.token] = .unreadableShorthand
            }
        }
        return result
    }

    /// The value each size token's rule has in `css` now, by token: what the last top-level rule
    /// for its selector sets its property to. A value that reads the token itself
    /// (`var(--content-width, 48rem)`) counts as its fallback. A `font` shorthand gives its size
    /// or line height, whichever the rule wants, when it comes after the longhand. Tokens no rule
    /// sets, or whose value comes from a shorthand that can't be read, are left out.
    static func currentValues(in css: String) -> [String: String] {
        scan(css).values
    }

    /// What `currentValues(in:)` returns, and the tokens whose value comes from a `font`
    /// shorthand that can't be read.
    private static func scan(_ css: String) -> (values: [String: String], unreadable: Set<String>) {
        var values: [String: String] = [:]
        var unreadable: Set<String> = []
        for rule in topLevelRules(in: css) {
            for sizeRule in rules where rule.selectors.contains(sizeRule.selector) {
                let properties = settingProperties(sizeRule.property)
                // The last one in the rule wins, whether it is the longhand or the shorthand.
                guard let declared = rule.declarations.last(where: { properties.contains($0.property) }) else { continue }
                if declared.property == "font" {
                    if let font = fontShorthand(declared.value) {
                        values[sizeRule.token] = sizeRule.property == "line-height" ? font.lineHeight : font.size
                        unreadable.remove(sizeRule.token)
                    } else {
                        values[sizeRule.token] = nil
                        unreadable.insert(sizeRule.token)
                    }
                } else {
                    values[sizeRule.token] = ownFallback(of: sizeRule.token, in: declared.value) ?? declared.value
                    unreadable.remove(sizeRule.token)
                }
            }
        }
        // A value that only read the token, with no fallback, gives nothing to keep.
        return (values.filter { !$0.value.isEmpty }, unreadable)
    }

    /// The properties whose declaration sets `property`: itself, and the `font` shorthand for
    /// `font-size` and `line-height`.
    private static func settingProperties(_ property: String) -> Set<String> {
        property == "font-size" || property == "line-height" ? [property, "font"] : [property]
    }

    /// The size and line height a `font` shorthand sets, or `nil` when they can't be read: a
    /// keyword such as `inherit` or a system font like `menu`, a value with `var()`, `env()` or
    /// `attr()`, or one that isn't a valid shorthand. With no `/`, the shorthand resets the line
    /// height to `normal`.
    ///
    /// `font: italic 600 18px/1.7 Georgia, serif` gives `18px` and `1.7`.
    static func fontShorthand(_ value: String) -> (size: String, lineHeight: String)? {
        let lower = value.lowercased()
        guard !["var(", "env(", "attr("].contains(where: { lower.contains($0) }) else { return nil }
        let parts = fontTokens(value)
        var index = 0
        // The style, variant, weight and width that may come before the size.
        while index < parts.count {
            let part = parts[index].lowercased()
            let afterOblique = index > 0 && parts[index - 1].lowercased() == "oblique"
            if fontPrefixKeywords.contains(part) || matches(part, number) || (afterOblique && matches(part, angle)) {
                index += 1
            } else {
                break
            }
        }
        guard index < parts.count, isFontSize(parts[index]) else { return nil }
        let size = parts[index]
        var lineHeight = "normal"
        index += 1
        if index < parts.count, parts[index] == "/" {
            guard index + 1 < parts.count, isLineHeight(parts[index + 1]) else { return nil }
            lineHeight = parts[index + 1]
            index += 2
        }
        // A shorthand with no font family is invalid, and the browser ignores it.
        guard index < parts.count, parts[index] != "/" else { return nil }
        return (size, lineHeight)
    }

    /// The keywords a `font` shorthand may have before its size.
    private static let fontPrefixKeywords: Set<String> = [
        "normal", "italic", "oblique", "small-caps", "bold", "bolder", "lighter",
        "ultra-condensed", "extra-condensed", "condensed", "semi-condensed",
        "semi-expanded", "expanded", "extra-expanded", "ultra-expanded",
    ]
    /// The keywords that name a font size.
    private static let fontSizeKeywords: Set<String> = [
        "xx-small", "x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large", "smaller", "larger",
    ]
    private static let number = #"^[+-]?([0-9]+(\.[0-9]+)?|\.[0-9]+)$"#
    private static let angle = #"^[+-]?([0-9]+(\.[0-9]+)?|\.[0-9]+)(deg|grad|rad|turn)$"#
    private static let length = #"^[+-]?([0-9]+(\.[0-9]+)?|\.[0-9]+)(%|[a-z]+)$"#

    /// `true` when all of `text` matches `pattern`.
    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `true` for a `calc()`, `clamp()`, `min()` or `max()` value.
    private static func isMath(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["calc(", "clamp(", "min(", "max("].contains(where: { lower.hasPrefix($0) }) && lower.hasSuffix(")")
    }

    /// `true` for a value that can be a shorthand's font size.
    private static func isFontSize(_ text: String) -> Bool {
        let lower = text.lowercased()
        return fontSizeKeywords.contains(lower) || (matches(lower, length) && !matches(lower, angle)) || isMath(lower)
    }

    /// `true` for a value that can be a shorthand's line height.
    private static func isLineHeight(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower == "normal" || matches(lower, number) || (matches(lower, length) && !matches(lower, angle)) || isMath(lower)
    }

    /// The parts of a `font` value: split at whitespace, with each `/` a part of its own, but not
    /// inside parentheses or quotes.
    private static func fontTokens(_ value: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        func flush() {
            if !current.isEmpty { parts.append(current) }
            current = ""
        }
        for character in value {
            if let open = quote {
                current.append(character)
                if character == open { quote = nil }
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                current.append(character)
                continue
            }
            if character == "(" {
                depth += 1
            } else if character == ")" {
                depth = max(0, depth - 1)
            } else if depth == 0, character.isWhitespace || character == "/" {
                flush()
                if character == "/" { parts.append("/") }
                continue
            }
            current.append(character)
        }
        flush()
        return parts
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
    /// top-level rules are what it would replace with the same value. What the at-rules set is
    /// read by `conditionalDeclarations(in:)` instead, so the block leaves those rules alone.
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
        parts(of: body).declarations
    }

    /// The selectors and property of each declaration in `css` that applies only under a
    /// condition or in a cascade layer: inside an at-rule such as `@media`, `@supports`,
    /// `@container` or `@layer`, whether the at-rule holds the style rule (`@media (…) { body {
    /// … } }`) or sits in it (`body { @media (…) { … } }`). Comments are removed first.
    ///
    /// A rule nested in a style rule (`main { p { … } }`) is for other elements and is skipped,
    /// except `&` alone, which is the same element.
    static func conditionalDeclarations(in css: String) -> [(selectors: [String], property: String)] {
        let stripped = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        var result: [(selectors: [String], property: String)] = []
        collectConditional(in: stripped, selectors: nil, conditional: false, into: &result)
        return result
    }

    /// Adds to `result` the declarations of `body` and the blocks in it that are conditional.
    ///
    /// - Parameters:
    ///   - body: A block's text, or the whole file.
    ///   - selectors: The style rule `body` belongs to; `nil` at the top level and directly in a
    ///     top-level at-rule.
    ///   - conditional: `true` inside an at-rule.
    private static func collectConditional(
        in body: String, selectors: [String]?, conditional: Bool,
        into result: inout [(selectors: [String], property: String)]
    ) {
        let content = parts(of: body)
        if conditional, let selectors {
            for found in content.declarations {
                result.append((selectors: selectors, property: found.property))
            }
        }
        for block in content.blocks {
            let prelude = collapsed(block.prelude)
            if prelude.hasPrefix("@") {
                collectConditional(in: block.body, selectors: selectors, conditional: true, into: &result)
                continue
            }
            let own = prelude.split(separator: ",").map { collapsed(String($0)) }
            if selectors == nil {
                collectConditional(in: block.body, selectors: own, conditional: conditional, into: &result)
            } else if own == ["&"] {
                collectConditional(in: block.body, selectors: selectors, conditional: conditional, into: &result)
            }
        }
    }

    /// The declarations directly in `body`, in order, and the blocks in it — each block's
    /// prelude (a selector or an at-rule) and its body.
    private static func parts(
        of body: String
    ) -> (declarations: [(property: String, value: String)], blocks: [(prelude: String, body: String)]) {
        var declarations: [(property: String, value: String)] = []
        var blocks: [(prelude: String, body: String)] = []
        var depth = 0
        var current = ""
        var prelude = ""
        var blockStart: String.Index?
        func flush() {
            if let found = declaration(from: current) { declarations.append(found) }
            current = ""
        }
        var index = body.startIndex
        while index < body.endIndex {
            let character = body[index]
            let next = body.index(after: index)
            if character == "{" {
                // What came before was a block's prelude, not a declaration.
                if depth == 0 {
                    prelude = current
                    current = ""
                    blockStart = next
                }
                depth += 1
            } else if character == "}" {
                if depth > 0 { depth -= 1 }
                if depth == 0 {
                    if let start = blockStart { blocks.append((prelude, String(body[start..<index]))) }
                    blockStart = nil
                    prelude = ""
                    current = ""
                }
            } else if depth == 0 {
                if character == ";" { flush() } else { current.append(character) }
            }
            index = next
        }
        if depth == 0 { flush() }
        return (declarations, blocks)
    }

    /// One `property: value` declaration: the property in lower case, the value with its
    /// whitespace collapsed and `!important` dropped; `nil` when `text` isn't one.
    private static func declaration(from text: String) -> (property: String, value: String)? {
        let parts = text.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let property = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        if let important = value.range(of: #"\s*!\s*important$"#, options: [.regularExpression, .caseInsensitive]) {
            value = String(value[..<important.lowerBound])
        }
        guard !property.isEmpty, !value.isEmpty else { return nil }
        return (property, collapsed(value))
    }

    /// `text` trimmed, with each run of whitespace (line breaks included) made one space.
    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
