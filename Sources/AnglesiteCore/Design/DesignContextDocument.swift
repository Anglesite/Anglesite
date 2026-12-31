import Foundation

/// Renders `Source/DESIGN.md` — the visual-system context an external agent (Codex, Claude Code,
/// an ACP backend) reads before touching a site's `Source/` repo, so its first edit doesn't drift
/// from the brand the owner just established in the design interview or theme wizard (#72, #1947).
///
/// The file follows the [design.md format](https://github.com/google-labs-code/design.md)
/// (#2555): the tokens sit in YAML front matter, named so ``DesignDocumentParser`` and
/// ``DesignDocumentTokenMapping`` read them straight back into the same `global.css` values, and
/// the prose sections use the spec's headings in its order (Overview, Colors, Typography, Layout,
/// Elevation & Depth, Shapes, Voice & Content Strategy). `Colors` and `Typography` are also
/// [Impeccable](https://impeccable.style/docs)'s headings, so its commands keep reading the file.
/// Pure string rendering — no I/O — so it's unit-testable without a filesystem; writing (and the
/// hand-authored-file gate) is ``DesignApplyService``'s job, same division of labor as
/// ``DesignTokenWriter``.
public enum DesignContextDocument {
    private static let appliedThemeHeading = "### Applied theme"

    /// The built-in theme or pack id that ``render(axes:cssVars:brandVoicePreamble:freedesignmdSystem:appliedThemeOrPackID:)``
    /// wrote into `markdown`. `nil` for a design that came from somewhere else.
    static func appliedThemeOrPackID(in markdown: String) -> String? {
        let lines = markdown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let heading = lines.firstIndex(of: appliedThemeHeading),
              let id = lines[(heading + 1)...].first(where: { !$0.isEmpty }),
              id.count > 2, id.hasPrefix("`"), id.hasSuffix("`") else { return nil }
        return String(id.dropFirst().dropLast())
    }

    /// Template token → design.md token path, in the order the front matter lists them — the
    /// same paths ``DesignDocumentSync`` keeps in step later. Template tokens with no entry
    /// (`color-link`, which holds a `var()`; the decoration lightness range, which follows the
    /// background) stay out of the front matter.
    static var tokenPaths: [(cssVar: String, path: [String])] {
        DesignDocumentSync.defaultPaths.map { ($0.cssVar, $0.path.split(separator: ".").map(String.init)) }
    }

    /// - Parameters:
    ///   - axes: The five design axes, when an interview produced them — `nil` for a flow that
    ///     applied a canned theme/system without running the axes conversation (the mood is
    ///     omitted in that case rather than guessing a mood from tokens alone).
    ///   - cssVars: The same `[String: String]` ``DesignApplyService`` writes into `global.css`
    ///     (see ``DesignTokenWriter``), keyed without the `--` prefix. Empty means no CSS was
    ///     written this apply (e.g. a freedesignmd system whose file couldn't be read) — the front matter
    ///     then has no tokens, and the Colors/Typography/Layout/Shapes sections are omitted
    ///     rather than rendered with nothing in them.
    ///   - brandVoicePreamble: ``BrandVoiceGuidance/preamble(conventions:businessType:)``'s
    ///     result, included verbatim when non-`nil`.
    ///   - freedesignmdSystem: The freedesignmd.com system the owner picked, when the design came
    ///     from that flow.
    ///   - appliedThemeOrPackID: The built-in theme or pack id that was applied, when any.
    /// - Returns: The whole file, starting with its front matter.
    public static func render(
        axes: DesignAxes?,
        cssVars: [String: String],
        brandVoicePreamble: String?,
        freedesignmdSystem: FreedesignmdSystem?,
        appliedThemeOrPackID: String?
    ) -> String {
        var sections: [String] = []

        var overview: [String] = []
        if let axes {
            let mood = DesignAxesCatalog.moodWords(for: axes).joined(separator: ", ")
            let rows = zip(DesignAxesCatalog.poleLabels, DesignAxesCatalog.moodWords(for: axes))
                .map { label, word -> String in
                    let value = axes[keyPath: label.keyPath]
                    return "| \(label.axis.capitalized) (\(label.low) ↔ \(label.high)) | \(value) | \(word) |"
                }
            overview.append("""
            ### Mood

            The design reads as **\(mood)** — each axis below is a value from 0 to 1.

            | Axis | Value | Reading |
            |------|-------|---------|
            \(rows.joined(separator: "\n"))
            """)
        }
        if let freedesignmdSystem {
            overview.append("""
            ### Design system

            Picked from freedesignmd.com: **\(freedesignmdSystem.name)** (`/system/\(freedesignmdSystem.slug)`).
            """)
        }
        if let appliedThemeOrPackID {
            overview.append("\(appliedThemeHeading)\n\n`\(appliedThemeOrPackID)`")
        }
        if !overview.isEmpty {
            sections.append((["## Overview"] + overview).joined(separator: "\n\n"))
        }

        let colorRows = tokenRows(cssVars, prefixes: ["color-"])
        if !colorRows.isEmpty {
            // The dark palette has the same token names in another block, so it is described
            // rather than listed: a table row is matched by token name when values change.
            let hasDarkPalette = cssVars.keys.contains { $0.hasPrefix(DesignDocumentTokenMapping.darkKeyPrefix + "color-") }
            let darkNote = hasDarkPalette ? """


            The dark-mode colors are in the front matter under `colors.dark`. They go in the \
            `@media (prefers-color-scheme: dark)` block of `src/styles/global.css`, under the same \
            names.
            """ : ""
            sections.append("""
            ## Colors

            These CSS custom properties in `src/styles/global.css` are the only source of palette \
            values — introduce a new color by changing one of these, not by hardcoding a hex value \
            elsewhere.

            | Token | Value |
            |-------|-------|
            \(colorRows.joined(separator: "\n"))
            """ + darkNote)
        }

        let typeRows = tokenRows(cssVars, prefixes: ["font-", "line-height-"])
        if !typeRows.isEmpty {
            sections.append("""
            ## Typography

            | Token | Value |
            |-------|-------|
            \(typeRows.joined(separator: "\n"))
            """)
        }

        let spacingRows = tokenRows(cssVars, prefixes: ["spacing-", "content-width"])
        if !spacingRows.isEmpty {
            var layoutNotes: [String] = []
            if cssVars["spacing-unit"] != nil {
                layoutNotes.append("Spacing is a multiple of this unit (`calc(var(--spacing-unit) * n)`).")
            }
            if cssVars["content-width"] != nil {
                layoutNotes.append("`--content-width` is the widest the page's content gets.")
            }
            sections.append("""
            ## Layout

            \(layoutNotes.joined(separator: " "))

            | Token | Value |
            |-------|-------|
            \(spacingRows.joined(separator: "\n"))
            """)
        }

        let shadowRows = tokenRows(cssVars, prefixes: ["shadow-"])
        if !shadowRows.isEmpty {
            sections.append("""
            ## Elevation & Depth

            `--shadow-sm` is for small raised things and `--shadow-md` for cards; `none` keeps \
            the design flat.

            | Token | Value |
            |-------|-------|
            \(shadowRows.joined(separator: "\n"))
            """)
        }

        let radiusRows = tokenRows(cssVars, prefixes: ["radius-"])
        if !radiusRows.isEmpty {
            sections.append("""
            ## Shapes

            | Token | Value |
            |-------|-------|
            \(radiusRows.joined(separator: "\n"))
            """)
        }

        if let brandVoicePreamble {
            sections.append("## Voice & Content Strategy\n\n\(brandVoicePreamble)")
        }

        let intro = """
        This file records this site's visual design system for any agent editing `Source/` — set \
        once in Anglesite's design interview or theme picker. Treat it as the single source of \
        truth for palette, type, and radius, not something to re-derive from the CSS. The tokens \
        in the front matter above follow the design.md format.
        """

        return ([frontMatter(cssVars), "", "# Design", "", intro] + sections.flatMap { ["", $0] })
            .joined(separator: "\n") + "\n"
    }

    /// The `---` front matter: the ownership marker as a YAML comment, the spec version, and the
    /// tokens ``tokenPaths`` names that `cssVars` holds.
    static func frontMatter(_ cssVars: [String: String]) -> String {
        var lines = ["---", GeneratedDesignDocument.frontMatterMarker, "version: alpha"]
        // Emit nested groups in first-seen order, opening each group once.
        var openPath: [String] = []
        for (cssVar, path) in tokenPaths {
            guard let value = cssVars[cssVar] else { continue }
            let groups = Array(path.dropLast())
            var shared = 0
            while shared < min(groups.count, openPath.count), groups[shared] == openPath[shared] { shared += 1 }
            for depth in shared..<groups.count {
                lines.append(String(repeating: "  ", count: depth) + "\(groups[depth]):")
            }
            openPath = groups
            lines.append(String(repeating: "  ", count: groups.count) + "\(path[path.count - 1]): \(yamlQuoted(value))")
        }
        lines.append("---")
        return lines.joined(separator: "\n")
    }

    /// `value` as a single-quoted YAML scalar. Single quotes keep a font list's double quotes and
    /// commas as they are; a single quote inside is doubled, YAML's only escape in this style.
    static func yamlQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// `true` when `content` is this document's own prior generated output (see
    /// ``GeneratedDesignDocument``) and therefore safe for ``DesignApplyService`` to overwrite.
    public static func isOwned(_ content: String?) -> Bool { GeneratedDesignDocument.isOwned(content) }

    private static func tokenRows(_ cssVars: [String: String], prefixes: [String]) -> [String] {
        cssVars.filter { entry in prefixes.contains { entry.key.hasPrefix($0) } }
            .sorted { $0.key < $1.key }
            .map { "| `--\($0.key)` | `\($0.value)` |" }
    }

}
