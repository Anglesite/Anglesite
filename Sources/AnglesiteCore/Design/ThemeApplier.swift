import Foundation

/// Applies a `Theme` to a site's `src/styles/global.css` by rewriting the values of the
/// `--<key>` custom properties the theme provides. Properties without a matching theme key
/// (spacing, radius, shadows, type scale) are left untouched. Pure + idempotent.
///
/// A plain key is written in the light and the dark palette. A `dark-` key
/// (``DesignDocumentTokenMapping/darkKeyPrefix``) is for the dark palette alone, so a theme can
/// have its own night colors.
public enum ThemeApplier {
    /// Failure modes for the file-writing overload.
    public enum ApplyError: Error, Sendable {
        /// `src/styles/global.css` doesn't exist at the expected path — the site isn't a
        /// recognizable template layout, so nothing is written rather than creating a stray file.
        case cssNotFound(URL)
    }

    /// The pure string transform: rewrites each `--<key>` declaration's value in `css` to the
    /// theme's. Split out from the file overload so it's testable without a filesystem. Assumes
    /// one declaration per line ending in `;` (true of all template-generated `global.css`
    /// files); unknown theme keys and unmatched properties pass through untouched.
    ///
    /// A `dark-` key (``DesignDocumentTokenMapping/darkKeyPrefix``) is a color's value in dark mode
    /// (`dark-color-accent`): it goes to the declarations in the stylesheet's dark rules, and the
    /// key without the prefix to the others. A key with no `dark-` partner is written in both.
    public static func apply(_ theme: Theme, toCSS css: String) -> String {
        let prefix = DesignDocumentTokenMapping.darkKeyPrefix
        var light: [String: String] = [:]
        var dark: [String: String] = [:]
        for (key, value) in theme.cssVars {
            if key.hasPrefix(prefix) {
                dark[String(key.dropFirst(prefix.count))] = value
            } else {
                light[key] = value
            }
        }
        guard !dark.isEmpty else { return rewriting(light, in: css) }
        dark.merge(light) { own, _ in own }

        var result = ""
        var position = css.startIndex
        for body in darkBodies(in: css) {
            result += rewriting(light, in: String(css[position..<body.lowerBound]))
            result += rewriting(dark, in: String(css[body]))
            position = body.upperBound
        }
        return result + rewriting(light, in: String(css[position...]))
    }

    /// `css` with the value of each `--<key>` declaration that `vars` names.
    private static func rewriting(_ vars: [String: String], in css: String) -> String {
        var result = css
        for (key, value) in vars {
            // Match `--key:` then everything up to the line-ending `;`, replace the value.
            // Pattern assumes one declaration per line with a trailing `;` (true of all
            // Astro-generated global.css files); multi-line values are intentionally not matched.
            let pattern = "(--" + NSRegularExpression.escapedPattern(for: key) + ":)[^;\\n]*;"
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = result as NSString
            // `$1` keeps `--key:`; template is literal so escape backslashes/$ in the value.
            let safeValue = value.replacingOccurrences(of: "\\", with: "\\\\")
                                 .replacingOccurrences(of: "$", with: "\\$")
            result = re.stringByReplacingMatches(
                in: result,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: "$1 " + safeValue + ";"
            )
        }
        let darkVars = theme.cssVars.filter { $0.key.hasPrefix(DesignDocumentTokenMapping.darkKeyPrefix) }
        guard !darkVars.isEmpty else { return result }
        return DesignApplyService.upsertRootVars(darkVars, in: result) ?? result
    }

    /// The bodies of the stylesheet's dark rules, in order: each `prefers-color-scheme: dark`
    /// block, and each `[data-theme="dark"]` rule outside one.
    private static func darkBodies(in css: String) -> [Range<String.Index>] {
        // A comment is matched first, so that a rule written in one isn't taken for a rule.
        let opening = #//\*[\s\S]*?\*/|(?:@media[^{}]*prefers-color-scheme:\s*dark|\[data-theme="dark"\])[^{}]*(\{)/#
        var bodies: [Range<String.Index>] = []
        var position = css.startIndex
        while let match = css[position...].firstMatch(of: opening) {
            position = match.range.upperBound
            guard let brace = match.1?.startIndex else { continue }
            guard let close = DesignApplyService.matchingCloseBrace(in: css, openingAt: brace) else { break }
            bodies.append(match.range.upperBound..<close)
            position = close
        }
        return bodies
    }

    /// Rewrites `siteDirectory`'s `src/styles/global.css` in place via ``apply(_:toCSS:)``.
    /// Throws ``ApplyError/cssNotFound(_:)`` rather than creating the file — a missing
    /// `global.css` means this isn't a template-shaped site, and writing one wouldn't be loaded
    /// by anything.
    public static func apply(_ theme: Theme, siteDirectory: URL, fileManager: FileManager = .default) throws {
        let cssURL = siteDirectory.appendingPathComponent("src/styles/global.css")
        guard fileManager.fileExists(atPath: cssURL.path) else {
            throw ApplyError.cssNotFound(cssURL)
        }
        let css = try String(contentsOf: cssURL, encoding: .utf8)
        let updated = apply(theme, toCSS: css)
        try updated.write(to: cssURL, atomically: true, encoding: .utf8)
    }
}
