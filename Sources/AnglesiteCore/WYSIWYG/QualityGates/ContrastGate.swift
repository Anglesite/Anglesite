import Foundation

/// WCAG contrast checks against the site's global design tokens (spec §6) — not per-block, since
/// the block model carries component props, not resolved computed style (design doc §3). Findings
/// anchor to `rootParentID`: there is no single block a color-pair choice belongs to, so the chip
/// renders as a page-level advisory (`quality-gates.ts`'s anchoring falls back to a fixed tray
/// position when `computeHandleRect` finds no element for `rootParentID`).
///
/// Both palettes are checked, because a visitor's system picks light or dark. The accent is checked
/// only on a site whose stylesheet draws text in it, as Astroplate's does. The template draws lines
/// and marks in it, and what the blocks draw with it adjusts itself to the page
/// (`src/lib/block-colors.css`).
public enum ContrastGate {
    private struct Pair {
        let foreground: String
        let background: String
        let label: String
        var isPlural = false
    }

    private static let textPairs: [Pair] = [
        Pair(foreground: "color-text", background: "color-background", label: "body text"),
        Pair(foreground: "color-text-muted", background: "color-background", label: "muted text"),
        Pair(foreground: "color-text", background: "color-surface", label: "text on surfaces"),
    ]

    public static func analyze(model: BlockModel, context: GateContext) throws -> [Finding] {
        findings(in: context.resolvedTokens, context: context, isDark: false)
            + findings(in: context.darkTokens, context: context, isDark: true)
    }

    private static func findings(in tokens: [String: String], context: GateContext, isDark: Bool) -> [Finding] {
        // Buttons are filled with the primary, and a theme's links can have a color of their own.
        let isPrimary = value(of: context.linkToken, in: tokens) == value(of: "color-primary", in: tokens)
        var pairs = textPairs + [Pair(
            foreground: context.linkToken, background: "color-background",
            label: isPrimary ? "links and buttons" : "links", isPlural: true)]
        if context.accentIsText {
            pairs.append(Pair(foreground: "color-accent", background: "color-background", label: "accented text"))
        }
        var findings: [Finding] = []
        for pair in pairs {
            guard let fg = value(of: pair.foreground, in: tokens),
                  let bg = value(of: pair.background, in: tokens)
            else { continue } // token not set for this theme — nothing to check
            guard !WCAGContrast.meetsAA(fg: fg, bg: bg) else { continue }
            let ratio = WCAGContrast.contrastRatio(fg, bg)
            findings.append(Finding(
                blockId: rootParentID,
                category: .contrast,
                // Both sides of the pair, not just the foreground: two of the pairs above share
                // `color-text` as their foreground, so a foreground-only discriminator gave them
                // the same `Finding.id` — and the engine's keyed diff would then silently collapse
                // two simultaneously-failing pairs into one chip, dropping a real finding. The two
                // palettes are kept apart for the same reason.
                discriminator: "\(pair.foreground)-on-\(pair.background)\(isDark ? "-dark" : "")",
                severity: .warning,
                message: "\(sentenceCased(pair.label)) \(pair.isPlural ? "are" : "is") hard to read\(isDark ? " in dark mode" : "") — the contrast ratio is \(String(format: "%.1f", ratio)):1, below the 4.5:1 most readers need."))
        }
        return findings
    }

    /// A token's own value, through each `var(--other)` that it points at.
    private static func value(of token: String, in tokens: [String: String]) -> String? {
        var name = token
        for _ in 0..<5 {
            guard let value = tokens[name] else { return nil }
            guard let reference = value.wholeMatch(of: /var\(\s*--([\w-]+)\s*(?:,[^)]*)?\)/) else { return value }
            name = String(reference.1)
        }
        return nil
    }

    /// Uppercases only the first character of an owner-facing label — `String.capitalized`
    /// title-cases *every* word, turning "links and buttons" into the oddly shouty "Links And
    /// Buttons" in a sentence the owner reads.
    private static func sentenceCased(_ label: String) -> String {
        label.prefix(1).uppercased() + label.dropFirst()
    }

    /// Parses `--name: value;` custom properties out of raw CSS text — the site's actual on-disk
    /// source of truth for its resolved tokens (design doc §3: there is no runtime token reader
    /// today, so this reads the same file the site itself renders from). Deliberately simple:
    /// matches `--token-name: value;` pairs anywhere in the text rather than parsing full CSS
    /// syntax.
    ///
    /// **First occurrence of a name wins**, and that is load-bearing rather than incidental.
    /// `global.css` declares the whole palette at the top-level `:root` and then *re-declares* the
    /// dark-scheme overrides inside a later `@media (prefers-color-scheme: dark)` block, so
    /// last-wins silently graded the light page against the dark palette — and, worse, kept doing so
    /// after an owner customized their theme, since the design-apply flow only ever rewrites the
    /// top-level `:root` block (see that file's own comment) and leaves the dark block stock.
    /// First-wins reads the light palette the owner actually chose, because `:root` always comes
    /// first, while still degrading gracefully on a file that declares its tokens under some other
    /// selector — where scoping strictly to a literal top-level `:root { … }` block would instead
    /// yield no tokens at all and leave the gate silently checking nothing.
    ///
    /// Comments go first: a theme's comment that names a token (`--color-primary:`) would otherwise
    /// take the declaration after it as its value.
    public static func parseCSSCustomProperties(from css: String) -> [String: String] {
        let css = css.replacing(/\/\*[\s\S]*?\*\//, with: "")
        var result: [String: String] = [:]
        let pattern = #"--([a-zA-Z0-9-]+)\s*:\s*([^;]+);"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
        let nsrange = NSRange(css.startIndex..<css.endIndex, in: css)
        regex.enumerateMatches(in: css, range: nsrange) { match, _, _ in
            guard let match, let nameRange = Range(match.range(at: 1), in: css), let valueRange = Range(match.range(at: 2), in: css) else { return }
            let name = String(css[nameRange])
            guard result[name] == nil else { return } // first declaration wins — see doc comment
            result[name] = css[valueRange].trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    /// What the stylesheet's `@media (prefers-color-scheme: dark)` block sets, read the same way.
    /// Empty when it has no such block.
    public static func parseDarkCSSCustomProperties(from css: String) -> [String: String] {
        let css = css.replacing(/\/\*[\s\S]*?\*\//, with: "")
        guard let opening = css.firstMatch(of: /@media[^{]*prefers-color-scheme:\s*dark[^{]*\{/) else { return [:] }
        var depth = 1
        var end = opening.range.upperBound
        while end < css.endIndex, depth > 0 {
            if css[end] == "{" { depth += 1 } else if css[end] == "}" { depth -= 1 }
            end = css.index(after: end)
        }
        return parseCSSCustomProperties(from: String(css[opening.range.upperBound..<end]))
    }

    /// The token that the stylesheet's `a { color: var(--…) }` rule reads. A theme's primary can be
    /// one color in both modes, and then its links have a token of their own (`color-link`, or a
    /// theme's `ap-link`), with another value in dark mode. `color-primary` when there is no such
    /// rule.
    public static func parseLinkToken(from css: String) -> String {
        let css = css.replacing(/\/\*[\s\S]*?\*\//, with: "")
        // `color` comes after `{`, `;` or a space: `background-color` is no text color.
        guard let rule = css.firstMatch(of: /(?m)^\s*a\s*\{(?:[^}]*?[;\s])?color:\s*var\(\s*--([\w-]+)/) else { return "color-primary" }
        return String(rule.1)
    }

    /// Whether a rule of the stylesheet has this token as its text color.
    public static func drawsText(in token: String, css: String) -> Bool {
        let css = css.replacing(/\/\*[\s\S]*?\*\//, with: "")
        return css.matches(of: /[{;\s]color:\s*var\(\s*--([\w-]+)/).contains { $0.1 == token }
    }
}
