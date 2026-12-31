// Sources/AnglesiteCore/Design/DesignApplyService.swift
import Foundation

/// One design-apply request: the CSS tokens to write plus the human-readable documents that
/// record why the design looks the way it does. Keeping the docs alongside the tokens means a
/// design is never applied without its rationale landing in the repo too.
public struct DesignApplyInput: Sendable {
    /// CSS custom properties to upsert into `global.css`'s top-level `:root` block (dark-palette
    /// keys — `color-link-dark`, and `dark-` keys such as `dark-color-background` — go to the dark
    /// `:root` instead), keyed *without* the `--` prefix (``DesignApplyService`` adds it). Empty means "no CSS change" —
    /// the docs are still written (see the inline note in `apply`).
    public let cssVars: [String: String]
    /// Full design rationale for `docs/design-rationale.md`; `nil` skips that file entirely (the
    /// file is overwritten, not appended — it documents the *current* design).
    public let rationaleMarkdown: String?
    /// Short brand description appended to `docs/brand.md` under a ``sourceLabel`` heading —
    /// appended, not overwritten, so the brand doc accumulates a history of applied designs.
    public let brandSummary: String
    /// Names the flow that produced this design (e.g. `design-interview`); becomes the heading
    /// of the `docs/brand.md` entry so successive applies stay attributable to their source.
    public let sourceLabel: String
    /// ``DesignContextDocument/render(axes:cssVars:brandVoicePreamble:freedesignmdSystem:appliedThemeOrPackID:)``'s
    /// output for `Source/DESIGN.md`, when the caller wants that file (re)generated; `nil` skips
    /// it entirely. Regenerated only when the file is absent or still owned by this generator —
    /// see ``GeneratedDesignDocument``.
    public let designContextMarkdown: String?
    /// ``ProductContextDocument/render(displayName:businessType:siteType:audienceAndIntentNotes:)``'s
    /// output for `Source/PRODUCT.md`, under the same ownership gate as ``designContextMarkdown``.
    public let productContextMarkdown: String?
    /// Whether to append the ``brandSummary`` entry to `docs/brand.md`. `false` for a small edit
    /// such as one colour changed in Design Settings, so the brand log records designs, not
    /// every adjustment (#2555).
    public let recordsBrandEntry: Bool
    /// The theme that ``cssVars`` come from, for its fonts and its style file. `nil` for a design
    /// that is not a theme's: the site then keeps the style file that it has.
    public let theme: Theme?

    /// Memberwise initializer — public so both design flows (theme wizard and interview) can
    /// build inputs from outside this file. `designContextMarkdown`/`productContextMarkdown`
    /// default to `nil` so existing call sites that don't render those documents are unaffected.
    public init(
        cssVars: [String: String], rationaleMarkdown: String?, brandSummary: String, sourceLabel: String,
        designContextMarkdown: String? = nil, productContextMarkdown: String? = nil, recordsBrandEntry: Bool = true,
        theme: Theme? = nil
    ) {
        self.cssVars = cssVars; self.rationaleMarkdown = rationaleMarkdown
        self.brandSummary = brandSummary; self.sourceLabel = sourceLabel
        self.designContextMarkdown = designContextMarkdown; self.productContextMarkdown = productContextMarkdown
        self.recordsBrandEntry = recordsBrandEntry
        self.theme = theme
    }
}

/// Receipt of a successful apply — what changed, for callers to surface in confirmation UI.
public struct AppliedDesign: Sendable, Equatable {
    /// The CSS vars that were written (echoes the input's `cssVars`; empty when the apply was
    /// docs-only).
    public let updatedVars: [String: String]
    /// `Source/`-relative paths of every file written, in write order.
    public let writtenFiles: [String]
    /// One-line notices for a generated document (`DESIGN.md`/`PRODUCT.md`) that was requested
    /// but left untouched because it's been hand-edited since the last apply — see
    /// ``GeneratedDesignDocument``. Empty when every requested document was writable, and always
    /// empty for callers who don't pass those documents at all — defaulted so existing
    /// `AppliedDesign(updatedVars:writtenFiles:)` call sites keep compiling unchanged.
    public let skippedNotices: [String]

    /// Explicit initializer (rather than the implicit memberwise one, which a `public` struct
    /// only gets `internal`) with `skippedNotices` defaulted so pre-#1947 call sites that built
    /// this with just `updatedVars`/`writtenFiles` keep compiling unchanged.
    public init(updatedVars: [String: String], writtenFiles: [String], skippedNotices: [String] = []) {
        self.updatedVars = updatedVars; self.writtenFiles = writtenFiles; self.skippedNotices = skippedNotices
    }
}

/// Why an apply failed. Distinguishes "the template file the tokens live in is missing or
/// malformed" (the first two cases — nothing was written) from a mid-write I/O failure, where
/// knowing what *did* get written matters.
public enum DesignApplyError: Error, Sendable, Equatable {
    /// `src/styles/global.css` couldn't be read — without it there is nowhere to put the tokens.
    case missingGlobalCSS
    /// `global.css` exists but has no top-level `:root { }` block to upsert into; the service
    /// refuses to guess a scope rather than inject tokens somewhere they'd be shadowed.
    case missingRootBlock
    /// A write failed partway. `partiallyWritten` lists the `Source/`-relative paths already on
    /// disk, so callers can report exactly what changed instead of implying nothing did.
    case writeFailed(message: String, partiallyWritten: [String])
}

/// The single writer for applying a design to a site's `Source/` directory — shared by the
/// built-in/freedesignmd theme-apply wizard and (later) the design-interview conversation, so
/// there is exactly one "write design to disk" implementation.
public enum DesignApplyService {
    /// The site's stylesheet, which holds its theme tokens, relative to `Source/`.
    public static let globalCSSRelativePath = "src/styles/global.css"
    static let rationaleRelativePath = "docs/design-rationale.md"
    /// Where the rationale lived before #2555. The name was easy to confuse with the site's
    /// `DESIGN.md` (the design.md token file agents read), so it moved to
    /// `rationaleRelativePath`; see `removingLegacyRationale(in:fileManager:)`.
    static let legacyRationaleRelativePath = "docs/DESIGN.md"
    /// The first line of every rationale Anglesite writes (`DesignTokenWriter.rationaleMarkdown`).
    /// A legacy file that starts with it is Anglesite's own; anything else is the owner's.
    static let rationaleHeading = "# Your Design System"
    static let brandRelativePath = "docs/brand.md"
    static let designContextRelativePath = "DESIGN.md"
    static let productContextRelativePath = "PRODUCT.md"
    static let agentContextRelativePath = "AGENTS.md"

    /// The `Source/`-relative files ``apply(_:to:fileManager:)-(_,URL,_)`` may write for `input`, so a
    /// caller can snapshot them first (an accepted assistant theme is one ⌘Z step, #2330).
    /// A theme's font files are left out: a snapshot holds text, and a font that nothing uses
    /// changes nothing on the site.
    public static func relativePaths(writtenBy input: DesignApplyInput) -> [String] {
        var paths: [String] = []
        if !input.cssVars.isEmpty {
            paths.append(globalCSSRelativePath)
            if input.theme != nil { paths.append(ThemeFiles.lookRelativePath) }
        }
        if input.rationaleMarkdown != nil { paths += [rationaleRelativePath, legacyRationaleRelativePath] }
        if input.recordsBrandEntry { paths.append(brandRelativePath) }
        // DESIGN.md is (re)generated when the caller renders one, and an existing one has its
        // tokens kept in step whenever CSS changes (#2555).
        if input.designContextMarkdown != nil || !input.cssVars.isEmpty { paths.append(designContextRelativePath) }
        if input.productContextMarkdown != nil { paths.append(productContextRelativePath) }
        paths.append(agentContextRelativePath)
        return paths
    }

    /// Applies `input` to a site's `Source/` directory: upserts the CSS vars into `global.css`
    /// (skipped when `cssVars` is empty — see the inline note), overwrites
    /// `docs/design-rationale.md` with the rationale (and removes Anglesite's own rationale from
    /// its old place, `docs/DESIGN.md`), appends the brand summary to `docs/brand.md`, and (re)generates the
    /// root-level `DESIGN.md`/`PRODUCT.md` agent-context documents when the caller provides them —
    /// skipping either one, with a note in ``AppliedDesign/skippedNotices``, if it's been
    /// hand-edited since this generator last wrote it (see ``GeneratedDesignDocument``). The two
    /// root-level documents are a distinct artifact from `docs/design-rationale.md`: that file is an
    /// owner-facing rationale for *this* apply, while `Source/DESIGN.md` is a living, external-
    /// agent-facing summary of the site's *current* design (#1947).
    ///
    /// Returns `Result` rather than throwing so the partial-write list travels with the failure
    /// (see ``DesignApplyError/writeFailed(message:partiallyWritten:)``). The CSS step comes
    /// first: it's the one that can fail *before* writing anything, so a stylesheet that can't take
    /// the values leaves the site untouched.
    public static func apply(
        _ input: DesignApplyInput,
        to sourceDirectory: URL,
        fileManager: FileManager = .default
    ) -> Result<AppliedDesign, DesignApplyError> {
        // An empty `cssVars` means the caller has no CSS tokens to write (e.g. a freedesignmd
        // system whose DESIGN.md couldn't be read — see ThemeApplyWizardModel).
        // Skip the global.css read/upsert/write entirely in that case: there is nothing to
        // change, so this flow must not hard-fail just because global.css or its `:root` block
        // is missing or malformed.
        //
        // Read before anything is written: whether the site's DESIGN.md still says only what
        // global.css says decides below whether it may be regenerated (#2555).
        let designURL = sourceDirectory.appendingPathComponent(designContextRelativePath)
        let existingDesign = try? String(contentsOf: designURL, encoding: .utf8)
        let cssBefore = (try? String(
            contentsOf: sourceDirectory.appendingPathComponent(globalCSSRelativePath), encoding: .utf8)) ?? ""
        let designIsRegenerable = existingDesign.map {
            GeneratedDesignDocument.isOwned($0) && DesignDocumentSync.matches($0, cssVars: siteVars(in: cssBefore))
        } ?? true

        var written: [String] = []
        if !input.cssVars.isEmpty {
            let cssURL = sourceDirectory.appendingPathComponent(globalCSSRelativePath)
            guard let original = try? String(contentsOf: cssURL, encoding: .utf8) else {
                return .failure(.missingGlobalCSS)
            }
            guard let upserted = upsertRootVars(input.cssVars, in: original) else {
                return .failure(.missingRootBlock)
            }
            let updatedCSS = input.theme.map { ThemeFiles.stylesheet(upserted, taking: $0) } ?? upserted
            do {
                // Ahead of the stylesheet, so that a preview never reads one that names a missing file.
                if let theme = input.theme {
                    written += try ThemeFiles.install(theme, css: updatedCSS, in: sourceDirectory, fileManager: fileManager)
                }
                try updatedCSS.write(to: cssURL, atomically: true, encoding: .utf8)
                written.append(globalCSSRelativePath)
            } catch {
                return .failure(.writeFailed(message: (error as NSError).localizedDescription, partiallyWritten: written))
            }
        }

        var notices: [String] = []
        do {
            if let rationaleMarkdown = input.rationaleMarkdown {
                let rationaleURL = sourceDirectory.appendingPathComponent(rationaleRelativePath)
                try fileManager.createDirectory(at: rationaleURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try rationaleMarkdown.write(to: rationaleURL, atomically: true, encoding: .utf8)
                written.append(rationaleRelativePath)
                if try removingLegacyRationale(in: sourceDirectory, fileManager: fileManager) {
                    written.append(legacyRationaleRelativePath)
                }
            }

            if input.recordsBrandEntry {
                let brandURL = sourceDirectory.appendingPathComponent(brandRelativePath)
                try fileManager.createDirectory(at: brandURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let existingBrand = (try? String(contentsOf: brandURL, encoding: .utf8)) ?? ""
                let entry = "\n## \(input.sourceLabel)\n\n\(input.brandSummary)\n"
                // Skip a repeat of the last entry, so applying the same design again (e.g. Try
                // Again after a later write failed) doesn't stack a duplicate.
                if !existingBrand.hasSuffix(entry) {
                    try (existingBrand + entry).write(to: brandURL, atomically: true, encoding: .utf8)
                }
                written.append(brandRelativePath)
            }

            if let designContextMarkdown = input.designContextMarkdown, designIsRegenerable {
                try fileManager.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
                try designContextMarkdown.write(to: designURL, atomically: true, encoding: .utf8)
                written.append(designContextRelativePath)
            } else if let existingDesign {
                // A DESIGN.md the owner wrote, imported or edited keeps its text; only the tokens
                // it already has follow the new values, so it never goes stale (#2555).
                let synced = DesignDocumentSync.updatingExistingTokens(existingDesign, to: input.cssVars)
                if synced != existingDesign {
                    try synced.write(to: designURL, atomically: true, encoding: .utf8)
                    written.append(designContextRelativePath)
                }
                if input.designContextMarkdown != nil {
                    notices.append(synced != existingDesign
                        ? "\(designContextRelativePath) has been edited by hand — only its design values were updated."
                        : "\(designContextRelativePath) has been edited by hand — leaving it as-is.")
                }
            }
            if let productContextMarkdown = input.productContextMarkdown {
                if let notice = try writeGeneratedDocument(
                    productContextMarkdown, relativePath: productContextRelativePath,
                    to: sourceDirectory, fileManager: fileManager, written: &written
                ) { notices.append(notice) }
            }
            // The agent pointer (#2555), written only when the site has none. After that it is
            // the owner's file — agents add notes to it — so it is never replaced or reported.
            let agentsURL = sourceDirectory.appendingPathComponent(agentContextRelativePath)
            if !fileManager.fileExists(atPath: agentsURL.path) {
                try AgentContextDocument.render().write(to: agentsURL, atomically: true, encoding: .utf8)
                written.append(agentContextRelativePath)
            }
        } catch {
            return .failure(.writeFailed(message: (error as NSError).localizedDescription, partiallyWritten: written))
        }

        return .success(AppliedDesign(updatedVars: input.cssVars, writtenFiles: written, skippedNotices: notices))
    }

    /// Removes `docs/DESIGN.md` when it is a rationale Anglesite wrote (it starts with
    /// `rationaleHeading`), now that the rationale lives at `docs/design-rationale.md`. Every
    /// apply already replaced that file whole, so removing it loses nothing an apply would have
    /// kept. A file that starts any other way is the owner's and stays.
    ///
    /// - Returns: `true` when the file was removed.
    static func removingLegacyRationale(in sourceDirectory: URL, fileManager: FileManager) throws -> Bool {
        let url = sourceDirectory.appendingPathComponent(legacyRationaleRelativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let firstLine = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true).first
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard firstLine == rationaleHeading else { return false }
        try fileManager.removeItem(at: url)
        return true
    }

    /// Writes `markdown` to `relativePath` unless a hand-edited file is already there — absent or
    /// still owned by this generator (``GeneratedDesignDocument/isOwned(_:)``) means safe to
    /// (re)write; anything else is left untouched and reported back as a one-line notice instead.
    private static func writeGeneratedDocument(
        _ markdown: String, relativePath: String, to sourceDirectory: URL,
        fileManager: FileManager, written: inout [String]
    ) throws -> String? {
        let url = sourceDirectory.appendingPathComponent(relativePath)
        let existing = try? String(contentsOf: url, encoding: .utf8)
        guard existing == nil || GeneratedDesignDocument.isOwned(existing) else {
            return "\(relativePath) has been edited by hand — leaving it as-is."
        }
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        written.append(relativePath)
        return nil
    }

    /// `applied` plus the site's text sizes, shadows and page width that `applied` doesn't set
    /// (``DesignDocumentTokenMapping``'s size slots), read from `global.css` — the values to
    /// render a `DESIGN.md` from. A theme or an interview sets only colours, fonts and shapes, so
    /// without this a regenerated `DESIGN.md` would drop a text size chosen in Design Settings.
    ///
    /// - Parameters:
    ///   - applied: The template values a design apply is about to write.
    ///   - sourceDirectory: The site's `Source/` folder.
    /// - Returns: `applied`, with the site's size tokens added.
    ///
    /// The site's dark colours that `applied` doesn't set are added too, under their `dark-` keys
    /// (and `color-link-dark`), where they differ from the template's own
    /// (`templateDarkPalette`): a dark palette a design left behind, or a pack's, is then
    /// described in `DESIGN.md`, while a site with the template's dark colours gets no
    /// `colors.dark` group it never chose.
    public static func designContextVars(_ applied: [String: String], sourceDirectory: URL) -> [String: String] {
        let css = (try? String(contentsOf: sourceDirectory.appendingPathComponent(globalCSSRelativePath), encoding: .utf8)) ?? ""
        let sizeKeys = Set(DesignDocumentTokenMapping.sizeSlots.map(\.cssVar))
        var vars = applied.merging(rootVars(in: css).filter { sizeKeys.contains($0.key) }) { applied, _ in applied }
        for (name, value) in darkRootVars(in: css) {
            guard let template = templateDarkPalette[name], template.lowercased() != value.lowercased() else { continue }
            let key = darkPaletteKey(name)
            if vars[key] == nil { vars[key] = value }
        }
        return vars
    }

    /// The template's own dark palette (`Resources/Template/src/styles/global.css`, the `:root`
    /// inside `@media (prefers-color-scheme: dark)`), by the names in that block, without its
    /// `--color-link: var(--color-link-dark)` line. A test keeps it equal to the template's file.
    static let templateDarkPalette: [String: String] = [
        "color-primary": "#60a5fa",
        "color-accent": "#fbbf24",
        "color-background": "#0f172a",
        "color-surface": "#1e293b",
        "color-text": "#e2e8f0",
        "color-text-muted": "#94a3b8",
        "color-link-dark": "#60a5fa",
        "color-success": "#4ade80",
        "color-danger": "#f87171",
    ]

    /// The template's own light colors, shapes and sizes (`Resources/Template/src/styles/global.css`).
    /// A test keeps it equal to the template's file.
    static let templateLightValues: [String: String] = [
        "color-background": "#ffffff",
        "color-surface": "#f8fafc",
        "color-text": "#1e293b",
        "color-text-muted": "#64748b",
        "color-success": "#15803d",
        "color-danger": "#b91c1c",
        "radius-sm": "0.25rem",
        "radius-md": "0.5rem",
        "radius-lg": "1rem",
        "font-size-body": "1rem",
        "line-height-body": "1.6",
        "font-size-h1": "2em",
        "font-size-h2": "1.5em",
        "font-size-h3": "1.17em",
        "shadow-sm": "none",
        "shadow-md": "none",
        "content-width": "72rem",
    ]

    /// What a theme made for the template's pages gives to a site with other pages, such as a theme
    /// pack's: every theme sets these, so the next theme always replaces them.
    static let valuesForAnyPage: Set<String> = [
        "color-primary", "color-accent", "color-link-dark", "dark-color-accent", "font-heading", "font-body",
    ]

    /// The design key for a dark-block name: `color-link-dark` as itself, any other name with
    /// the `dark-` prefix (``DesignDocumentTokenMapping/darkKeyPrefix``).
    static func darkPaletteKey(_ name: String) -> String {
        darkSchemeKeys.contains(name) ? name : DesignDocumentTokenMapping.darkKeyPrefix + name
    }

    /// Whether a design brings a dark palette of its own: a `dark-` key
    /// (``DesignDocumentTokenMapping/darkKeyPrefix``) besides the accent. A built-in theme sets
    /// `color-link-dark` and `dark-color-accent` alone, both chosen for the template's dark page.
    ///
    /// - Parameter vars: The template values the design sets.
    /// - Returns: `false` when the design's dark page is the template's.
    static func hasDarkPalette(_ vars: [String: String]) -> Bool {
        vars.keys.contains { $0.hasPrefix(DesignDocumentTokenMapping.darkKeyPrefix) && $0 != "dark-color-accent" }
    }

    /// `applied`, made a whole design for dark mode too (#2555): when it sets no dark colours of
    /// its own (`hasDarkPalette`), the site's dark palette goes back to the template's, so a theme
    /// or interview applied after a design with `colors.dark` doesn't keep that design's dark
    /// background, text and primary under its own light colours. A `color-link-dark` or
    /// `dark-color-accent` that `applied` sets (a built-in theme's, chosen for the template's dark
    /// background) is kept.
    ///
    /// Callers that apply a whole design (a built-in theme, the design interview, a freedesignmd
    /// system, a design file) pass their tokens through this before rendering `DESIGN.md` and
    /// applying; Design Settings, which adjusts single values, doesn't, so a save there
    /// changes only the dark colours that the owner changed.
    ///
    /// Only a stylesheet whose dark block is the base template's (it has the
    /// `--color-link: var(--color-link-dark)` line) is changed, and only the names that block
    /// already declares whose values differ: a stylesheet with no dark block is left as it is, and
    /// so is a theme pack's dark palette, apart from its accent. That one becomes the new accent, made
    /// light enough to read on the pack's dark cards.
    ///
    /// On such a page a theme made for the template gives only its primary, its accent and its fonts
    /// (`valuesForAnyPage`). Its page colors, corners and sizes fit the template's pages, and a
    /// later theme that doesn't set them could not take them away.
    ///
    /// A theme with a style file (``Theme/look``) also sets a light palette, shapes and sizes that
    /// belong to it. When `theme` has one, or the site's theme before did, those that `applied`
    /// doesn't set go back to the template's (`templateLightValues`).
    ///
    /// - Parameters:
    ///   - applied: The template values a whole-design apply is about to write.
    ///   - sourceDirectory: The site's `Source/` folder.
    ///   - theme: The theme that `applied` comes from, if it is a theme's.
    /// - Returns: `applied`, with the template's values added where the site's differ.
    public static func wholeDesignVars(
        _ applied: [String: String], sourceDirectory: URL, theme: Theme? = nil
    ) -> [String: String] {
        guard !applied.isEmpty else { return applied }
        let css = (try? String(contentsOf: sourceDirectory.appendingPathComponent(globalCSSRelativePath), encoding: .utf8)) ?? ""
        let isTemplatePage = ThemeFiles.takesLook(css)
        var applied = applied
        if let theme, theme.pack == nil, !isTemplatePage {
            applied = applied.filter {
                // A caller's theme can have the names with the CSS `--`.
                theme.cssVars[$0.key] == nil || valuesForAnyPage.contains(String($0.key.drop { $0 == "-" }))
            }
        }
        var vars = applied
        if let theme, isTemplatePage, theme.look != nil || ThemeFiles.hasLook(sourceDirectory: sourceDirectory) {
            let light = rootVars(in: css)
            vars.merge(templateLightValues.filter { key, value in light[key].map { $0.lowercased() != value } ?? false }) { own, _ in own }
        }
        guard !hasDarkPalette(applied) else { return vars }
        let dark = darkRootVars(in: css)
        guard isTemplatePage else {
            // A theme pack's dark palette is its own and stays, but its accent belongs to the theme
            // that this design replaces.
            if let accent = applied["dark-color-accent"] ?? applied["color-accent"], dark["color-accent"] != nil,
               let ground = dark["color-surface"] ?? dark["color-background"] {
                vars["dark-color-accent"] = WCAGContrast.suggestReadable(fg: accent, bg: ground)
            }
            return vars
        }
        for (name, value) in templateDarkPalette {
            guard let current = dark[name], current.lowercased() != value.lowercased() else { continue }
            let key = darkPaletteKey(name)
            if vars[key] == nil { vars[key] = value }
        }
        return vars
    }

    /// The `--name: value;` declarations of the first top-level `:root` block in `css`, keyed
    /// without `--`. Comments go first, since they can hold `;` and `:` of their own.
    ///
    /// - Parameter css: A stylesheet, usually the site's `global.css`.
    /// - Returns: Name → value; empty when there is no `:root` block.
    public static func rootVars(in css: String) -> [String: String] {
        let stripped = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        guard let open = stripped.range(of: ":root {") ?? stripped.range(of: ":root{"),
              let close = stripped[open.upperBound...].firstIndex(of: "}") else { return [:] }
        return declarations(in: stripped[open.upperBound..<close])
    }

    /// The `--name: value;` declarations of the dark palette's `:root` block — the one directly
    /// inside `@media (prefers-color-scheme: dark)` — keyed without `--` and by their names in that
    /// block (`color-background`, not `dark-color-background`). Comments go first, as in
    /// ``rootVars(in:)``.
    ///
    /// - Parameter css: A stylesheet, usually the site's `global.css`.
    /// - Returns: Name → value; empty when there is no dark block.
    public static func darkRootVars(in css: String) -> [String: String] {
        let stripped = css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        guard let dark = darkRootBlockRange(in: stripped) else { return [:] }
        return declarations(in: stripped[dark.open..<dark.close])
    }

    /// The site's template values as a design reads them (#2555): ``rootVars(in:)``, plus the
    /// dark palette from ``darkRootVars(in:)`` under its `dark-` keys
    /// (``DesignDocumentTokenMapping/darkKeyPrefix``) and `color-link-dark` as itself. The dark
    /// block's `--color-link` (a `var()`) is left out. This is what a `DESIGN.md` is compared with
    /// to tell whether it says anything `global.css` doesn't.
    ///
    /// - Parameter css: A stylesheet, usually the site's `global.css`.
    /// - Returns: Key → value.
    public static func siteVars(in css: String) -> [String: String] {
        var vars = rootVars(in: css)
        for (key, value) in darkRootVars(in: css) where key != "color-link" {
            vars[darkSchemeKeys.contains(key) ? key : DesignDocumentTokenMapping.darkKeyPrefix + key] = value
        }
        return vars
    }

    /// The `--name: value` declarations in a block's body, keyed without `--`.
    private static func declarations(in body: Substring) -> [String: String] {
        var vars: [String: String] = [:]
        for declaration in body.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard key.hasPrefix("--") else { continue }
            vars[String(key.dropFirst(2))] = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return vars
    }

    /// Tokens that belong to the template's dark palette, `@media (prefers-color-scheme: dark)
    /// { :root { … } }`, rather than the top-level `:root` (#2457). A built-in theme sets
    /// `color-link-dark`, its link colour on the dark page; written into the light block it would
    /// be dead and the dark block would keep the previous theme's value.
    static let darkSchemeKeys: Set<String> = ["color-link-dark"]

    /// `true` for a key that goes into the dark palette's block: one of `darkSchemeKeys`, or a
    /// `dark-` key (``DesignDocumentTokenMapping/darkKeyPrefix``) such as `dark-color-background`.
    static func isDarkPaletteKey(_ key: String) -> Bool {
        darkSchemeKeys.contains(key) || key.hasPrefix(DesignDocumentTokenMapping.darkKeyPrefix)
    }

    /// The dark-block declarations among `vars`, by their names in that block:
    /// `darkSchemeKeys` as they are, `dark-` keys without the prefix (#2555). `dark-color-link` is
    /// dropped, so the block's own `--color-link: var(--color-link-dark)` line never changes.
    static func darkBlockVars(_ vars: [String: String]) -> [String: String] {
        var dark: [String: String] = [:]
        for (key, value) in vars where isDarkPaletteKey(key) {
            let name = darkSchemeKeys.contains(key) ? key : String(key.dropFirst(DesignDocumentTokenMapping.darkKeyPrefix.count))
            guard name != "color-link", !name.isEmpty else { continue }
            dark[name] = value
        }
        return dark
    }

    /// Replaces or appends `--<key>: <value>;` lines inside the top-level `:root { ... }` block,
    /// leaving everything else in the file untouched. Dark-palette keys (`darkSchemeKeys`, and
    /// `dark-` keys under their names without the prefix) go to the dark palette's `:root`
    /// instead, and to the `:root[data-theme="dark"]` rule of a stylesheet that has one. They are
    /// dropped when the file has none: a stylesheet without that block has nothing that reads
    /// them. Returns `nil` if no top-level `:root` block is found.
    static func upsertRootVars(_ vars: [String: String], in css: String) -> String? {
        let darkVars = darkBlockVars(vars)
        let lightVars = vars.filter { !isDarkPaletteKey($0.key) }
        guard let (openBrace, closeBrace) = topLevelRootBlockRange(in: css) else { return nil }
        let updated = upsertVars(lightVars, in: css, body: openBrace..<closeBrace)
        guard !darkVars.isEmpty, let dark = darkRootBlockRange(in: updated) else { return updated }
        let inSystemDark = upsertVars(darkVars, in: updated, body: dark.open..<dark.close)
        guard let chosen = rootBlockRange(in: inSystemDark, selector: #":root[data-theme="dark"]"#) else { return inSystemDark }
        return upsertVars(darkVars, in: inSystemDark, body: chosen.open..<chosen.close)
    }

    /// The replace-or-append step of `upsertRootVars(_:in:)` for one block whose body is
    /// `bodyRange` (between its braces).
    private static func upsertVars(_ vars: [String: String], in css: String, body bodyRange: Range<String.Index>) -> String {
        guard !vars.isEmpty else { return css }
        let (openBrace, closeBrace) = (bodyRange.lowerBound, bodyRange.upperBound)

        var body = String(css[openBrace..<closeBrace])
        var remaining = vars

        for key in vars.keys {
            // Replace every occurrence, not just the first: a hand-edited `:root` block can
            // declare the same custom property twice, and CSS gives the *last* declaration
            // precedence — leaving an earlier duplicate stale would silently keep the old value
            // in effect even though this function reports the var as updated.
            // A comment can name a property too ("--color-primary:"). It matches as a whole and stays,
            // or the replacement would run past its end and take the next declaration with it.
            let pattern = #"/\*[\s\S]*?\*/|(--\#(NSRegularExpression.escapedPattern(for: key))\s*:\s*)[^;]*;"#
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(body.startIndex..<body.endIndex, in: body)
            let matches = re.matches(in: body, range: range).filter { $0.range(at: 1).location != NSNotFound }
            guard !matches.isEmpty else { continue }
            for match in matches.reversed() {
                guard let matchRange = Range(match.range, in: body) else { continue }
                body.replaceSubrange(matchRange, with: "--\(key): \(vars[key]!);")
            }
            remaining.removeValue(forKey: key)
        }

        if !remaining.isEmpty {
            let sorted = remaining.sorted(by: { $0.key < $1.key })
            // A nested block (the dark palette's `:root` inside its `@media`) ends with the
            // closing brace's indent. New lines go above it, one level deeper, so the brace stays
            // where it was.
            let closingIndent = String(body.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
            if !closingIndent.isEmpty, let lastBreak = body.lastIndex(of: "\n"),
               body[body.index(after: lastBreak)...].allSatisfy({ $0 == " " || $0 == "\t" }) {
                let additions = sorted.map { "\(closingIndent)  --\($0.key): \($0.value);" }.joined(separator: "\n")
                body = String(body[...lastBreak]) + additions + "\n" + closingIndent
            } else {
                let additions = sorted.map { "  --\($0.key): \($0.value);" }.joined(separator: "\n")
                if !body.hasSuffix("\n") { body += "\n" }
                body += additions + "\n"
            }
        }

        return String(css[css.startIndex..<openBrace]) + body + String(css[closeBrace...])
    }

    /// The body range of the `:root { ... }` rule directly inside a top-level
    /// `@media (prefers-color-scheme: dark)` block (the template's dark palette), or `nil` when
    /// the stylesheet has none. A stylesheet that lets a visitor's own choice win (Cactus) has
    /// `:root:not([data-theme="light"])` there instead.
    static func darkRootBlockRange(in css: String) -> (open: String.Index, close: String.Index)? {
        var depth = 0
        var i = css.startIndex
        while i < css.endIndex {
            let c = css[i]
            if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
            } else if depth == 0, css[i...].hasPrefix("@media"),
                      let open = css[i...].firstIndex(of: "{") {
                let prelude = css[i..<open].replacingOccurrences(of: " ", with: "")
                guard prelude.contains("prefers-color-scheme:dark"),
                      let close = matchingCloseBrace(in: css, openingAt: open) else {
                    i = css.index(after: i)
                    continue
                }
                let inner = String(css[css.index(after: open)..<close])
                if let root = topLevelRootBlockRange(in: inner)
                    ?? rootBlockRange(in: inner, selector: #":root:not([data-theme="light"])"#) {
                    let offset = css.distance(from: css.startIndex, to: css.index(after: open))
                    let lower = css.index(css.startIndex, offsetBy: offset + inner.distance(from: inner.startIndex, to: root.open))
                    let upper = css.index(css.startIndex, offsetBy: offset + inner.distance(from: inner.startIndex, to: root.close))
                    return (lower, upper)
                }
                // Past the whole block: its `{` was never counted, so its `}` must not be either.
                i = css.index(after: close)
                continue
            }
            i = css.index(after: i)
        }
        return nil
    }

    /// Scans `css` for the first `:root { ... }` rule declared at the top level of the
    /// stylesheet (brace depth 0), returning the range of its body (between the braces,
    /// exclusive). Skips `:root` occurrences that are:
    /// - part of a compound selector, e.g. `:root[data-theme="dark"]` (no `{` immediately
    ///   after `:root`, modulo whitespace), or
    /// - nested inside another block, e.g. a `:root` re-declared inside
    ///   `@media (prefers-color-scheme: dark) { :root { ... } }` — a plain substring/regex
    ///   search for `:root` can't tell this apart from the real top-level rule, and would
    ///   silently upsert tokens into the wrong scope.
    static func topLevelRootBlockRange(in css: String) -> (open: String.Index, close: String.Index)? {
        rootBlockRange(in: css, selector: ":root")
    }

    /// ``topLevelRootBlockRange(in:)`` for a rule with exactly this selector.
    private static func rootBlockRange(
        in css: String, selector: String
    ) -> (open: String.Index, close: String.Index)? {
        var depth = 0
        var i = css.startIndex
        while i < css.endIndex {
            let c = css[i]
            if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
            } else if depth == 0, css[i...].hasPrefix(selector) {
                var j = css.index(i, offsetBy: selector.count)
                while j < css.endIndex, css[j].isWhitespace { j = css.index(after: j) }
                if j < css.endIndex, css[j] == "{" {
                    guard let close = matchingCloseBrace(in: css, openingAt: j) else { return nil }
                    return (css.index(after: j), close)
                }
            }
            i = css.index(after: i)
        }
        return nil
    }

    /// Finds the index of the `}` that closes the `{` at `openBrace`, accounting for nested
    /// braces inside the block.
    static func matchingCloseBrace(in css: String, openingAt openBrace: String.Index) -> String.Index? {
        var depth = 1
        var k = css.index(after: openBrace)
        while k < css.endIndex {
            if css[k] == "{" { depth += 1 }
            else if css[k] == "}" {
                depth -= 1
                if depth == 0 { return k }
            }
            k = css.index(after: k)
        }
        return nil
    }
}

public extension DesignApplyService {
    /// Package-typed convenience: resolves the `.anglesite` package's `Source/` directory and
    /// applies there, so callers holding an `AnglesitePackage` don't reach into its layout
    /// themselves.
    static func apply(
        _ input: DesignApplyInput,
        to package: AnglesitePackage,
        fileManager: FileManager = .default
    ) -> Result<AppliedDesign, DesignApplyError> {
        apply(input, to: package.sourceURL, fileManager: fileManager)
    }
}
