// Sources/AnglesiteCore/Design/ThemeApplyWizardModel.swift
import Foundation
import Observation
// URLSession lives in FoundationNetworking on non-Darwin platforms (swift-corelibs-foundation);
// this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Drives the "apply a design" wizard: pick a source (built-in theme, a freedesignmd.com system,
/// or a `DESIGN.md` file), pick within that source, review, then apply via `DesignApplyService`.
/// Shared by every source so there is exactly one wizard-state machine rather than one per
/// source.
@MainActor @Observable
public final class ThemeApplyWizardModel: Identifiable {
    /// The wizard's pages. `Int`-raw so step order is explicit; only one of
    /// `pickBuiltIn`/`browseFreedesignmd`/`pickDesignFile` is ever visited in a given run, per the
    /// chosen source.
    public enum Step: Int, CaseIterable {
        /// Choose between the built-in gallery and freedesignmd.com.
        case pickSource
        /// Built-in path: pick a theme from the catalog.
        case pickBuiltIn
        /// freedesignmd path: pick a design system from the ranked candidates.
        case browseFreedesignmd
        /// Design-file path: use the site's own `DESIGN.md` or choose one to import (#2555).
        case pickDesignFile
        /// Confirm the selection before writing anything.
        case review
        /// The apply is running (or finished — check ``ThemeApplyWizardModel/applyResult``); no
        /// further navigation.
        case applying
    }
    /// Which design source the owner chose on the first step.
    public enum Source: Equatable {
        /// A theme bundled with the app's template (`ThemeCatalog`).
        case builtIn
        /// A design system fetched from freedesignmd.com.
        case freedesignmd
        /// A `DESIGN.md` file in the design.md format — the site's own, or one the owner
        /// imports (#2555).
        case designFile
    }

    /// A `DESIGN.md` the wizard has read, with what its tokens map to.
    public struct DesignFile: Sendable, Equatable {
        /// The file's name as the owner knows it, for the review step.
        public let fileName: String
        /// The file's full text — written to the site's `DESIGN.md` on apply when it came from
        /// outside the site.
        public let markdown: String
        /// The parsed file.
        public let document: DesignDocument
        /// What its tokens fill in the template, and what they leave out.
        public let mapping: DesignDocumentTokenMapping
        /// `true` when this is the site's own `DESIGN.md`, which apply then leaves as it is.
        public let isSiteFile: Bool

        /// Reads `markdown` and maps its tokens.
        ///
        /// - Parameters:
        ///   - fileName: The name to show for the file.
        ///   - markdown: The file's text.
        ///   - isSiteFile: Whether the text is the site's own `DESIGN.md`.
        public init(fileName: String, markdown: String, isSiteFile: Bool) {
            self.fileName = fileName
            self.markdown = markdown
            let document = DesignDocumentParser.parse(markdown)
            self.document = document
            self.mapping = DesignDocumentTokenMapping.map(document)
            self.isSiteFile = isSiteFile
        }
    }

    /// Stable identity for SwiftUI sheet/window presentation of one wizard run.
    public let id = UUID()
    /// The page currently shown; mutate via ``advance()``/``back()`` so the source-dependent
    /// branching stays in one place.
    public var step: Step = .pickSource
    /// The chosen source; `nil` until the first step is answered (which is what gates Continue).
    /// Changing it discards any contrast fixes, like choosing a different theme does.
    public var source: Source? {
        didSet { if source != oldValue { tokenOverrides = [:] } }
    }
    /// The chosen built-in theme's id, when `source == .builtIn`. Choosing a different theme
    /// discards any contrast fixes made to the previous one.
    public var selectedBuiltInID: String? {
        get { builtInChoice?.id }
        set { if newValue != builtInChoice?.id { builtInChoice = newValue.map { ThemeChoice(id: $0) } } }
    }
    /// The chosen built-in theme, with the colors that the owner's description gives to it.
    public var builtInChoice: ThemeChoice? {
        didSet { if builtInChoice != oldValue { tokenOverrides = [:] } }
    }
    /// The search field over the built-in themes, which also takes a description of one.
    public let themeSearch: ThemeSearch
    /// Token values the owner accepted from a contrast fix (#2021), layered over the selected
    /// theme's own values in ``effectiveCSSVars``. Keyed like the theme's `cssVars`.
    public private(set) var tokenOverrides: [String: String] = [:]
    /// The ranked freedesignmd systems to offer (top 10 by business-type keyword match), loaded
    /// when the owner picks the freedesignmd source. Empty until then — or on fetch failure, in
    /// which case ``fetchError`` says why.
    public var freedesignmdCandidates: [FreedesignmdSystem] = []
    /// The chosen freedesignmd system's slug, when `source == .freedesignmd`. Choosing another
    /// system discards the one read before (and so any contrast fixes made to it).
    public var selectedFreedesignmdSlug: String? {
        didSet {
            if selectedFreedesignmdSlug != oldValue {
                abandonFreedesignmdRead()
                freedesignmdDesign = nil
                freedesignmdReadSlug = nil
            }
        }
    }
    /// The chosen freedesignmd system's own `DESIGN.md`, read when the owner continues from the
    /// system list (#2555). It goes through the same reader and token mapping as a design file
    /// the owner imports, so the review step shows its colours and readability findings and
    /// ``apply()`` writes its tokens. `nil` until then, or when the file couldn't be fetched —
    /// apply then records only the system's description, as it did before the import existed.
    public private(set) var freedesignmdDesign: DesignFile? {
        didSet { if freedesignmdDesign != oldValue { tokenOverrides = [:] } }
    }
    /// `true` while the chosen system's `DESIGN.md` is being fetched; Continue waits for it.
    public private(set) var isReadingFreedesignmdDesign = false
    /// The design file read on the design-file step, when `source == .designFile`. Reading
    /// another file discards any contrast fixes, like choosing a different theme does.
    public private(set) var designFile: DesignFile? {
        didSet { if designFile != oldValue { tokenOverrides = [:] } }
    }
    /// The site's business type, used to rank freedesignmd candidates by keyword relevance.
    public var businessType: String
    /// Terminal outcome of ``apply()`` — `nil` while the wizard is still in progress. Setter is
    /// internal: only the wizard's own apply flow may decide the outcome.
    public internal(set) var applyResult: Result<AppliedDesign, DesignApplyError>?
    /// The error from fetching the freedesignmd catalog, when that failed — kept separate from
    /// ``applyResult`` because a fetch failure is recoverable (go back, retry, or pick a
    /// built-in theme), not a terminal outcome. The app writes the owner sentence and shows this
    /// error only under Show Details (#2292); AnglesiteCore isn't localized.
    public internal(set) var fetchError: (any Error)?

    /// The built-in theme catalog to offer — held by the model so the gallery view and
    /// ``selectedBuiltInTheme`` resolve against the same catalog instance.
    public let catalog: ThemeCatalog
    /// The themes of the built-in step.
    public var builtInThemes: [Theme] { catalog.offeredForExistingSite }
    private let package: AnglesitePackage
    private let session: URLSession
    /// The site's dark palette as `global.css` had it when the wizard opened, by its names in the
    /// dark block — what a design's dark colours are checked against (``darkContrastFindings``).
    private let siteDarkPalette: [String: String]

    /// Creates one wizard run for `package`. `session` is injectable so tests can stub the
    /// freedesignmd fetches without network access. The default `themeSearch` finds names only.
    public init(
        catalog: ThemeCatalog, businessType: String, package: AnglesitePackage, session: URLSession = .shared,
        themeSearch: ThemeSearch = ThemeSearch()
    ) {
        self.catalog = catalog
        self.themeSearch = themeSearch
        self.businessType = businessType
        self.package = package
        self.session = session
        let css = (try? String(
            contentsOf: package.sourceURL.appendingPathComponent(DesignApplyService.globalCSSRelativePath),
            encoding: .utf8)) ?? ""
        siteDarkPalette = DesignApplyService.darkRootVars(in: css)
    }

    /// The full ``Theme`` for ``builtInChoice``, resolved against ``catalog`` and with the chosen
    /// colors — `nil` when nothing is selected or the id isn't in the catalog.
    public var selectedBuiltInTheme: Theme? {
        builtInChoice.flatMap { choice in catalog.theme(id: choice.id)?.recolored(choice.colors) }
    }

    /// The tokens ``apply()`` will write: the selected built-in theme's `cssVars`, or what the
    /// design file's or freedesignmd system's tokens map to, with ``tokenOverrides`` on top. Empty
    /// for a freedesignmd system whose `DESIGN.md` hasn't been read (or couldn't be).
    public var effectiveCSSVars: [String: String] {
        let base: [String: String]
        switch source {
        case .builtIn:
            guard let theme = selectedBuiltInTheme else { return [:] }
            base = DesignTokenWriter.templateCSSVars(for: theme)
        case .designFile, .freedesignmd:
            guard let file = importedDesign else { return [:] }
            base = file.mapping.cssVars
        case nil:
            return [:]
        }
        return base.merging(tokenOverrides) { _, override in override }
    }

    /// The design file whose tokens the current source applies: the imported or site
    /// `DESIGN.md`, or the freedesignmd system's own one.
    private var importedDesign: DesignFile? {
        switch source {
        case .designFile: return designFile
        case .freedesignmd: return freedesignmdDesign
        case .builtIn, nil: return nil
        }
    }

    /// Reads a `DESIGN.md` the owner chose to import. Replaces any file read before.
    ///
    /// - Parameters:
    ///   - markdown: The file's text.
    ///   - fileName: The file's name, shown on the review step.
    public func loadDesignFile(markdown: String, fileName: String) {
        designFile = DesignFile(fileName: fileName, markdown: markdown, isSiteFile: false)
    }

    /// Reads the site's own `Source/DESIGN.md` as the design to apply — the file an owner, an
    /// outside agent or a generator such as the Kunu Labs one put there. Leaves ``designFile`` as
    /// it is when the site has no such file, or only the copy Anglesite generated from the
    /// current theme, or a file whose values `global.css` already has (applying either would
    /// change nothing).
    public func loadSiteDesignFile() {
        let url = package.sourceURL.appendingPathComponent(DesignApplyService.designContextRelativePath)
        guard let markdown = try? String(contentsOf: url, encoding: .utf8),
              !GeneratedDesignDocument.isOwned(markdown) else { return }
        let css = (try? String(
            contentsOf: package.sourceURL.appendingPathComponent(DesignApplyService.globalCSSRelativePath),
            encoding: .utf8)) ?? ""
        guard !DesignDocumentSync.matches(markdown, cssVars: DesignApplyService.siteVars(in: css)) else { return }
        designFile = DesignFile(fileName: "DESIGN.md", markdown: markdown, isSiteFile: true)
    }

    /// `true` when the design being applied says it is made for dark mode — freedesignmd's
    /// `default_mode: dark`, as in 9 of its 31 systems. The template's page is light, so the site
    /// takes the file's light palette, and its dark palette only in dark mode; the review step
    /// says so, so the system's description ("acid-green chrome on black") isn't read as what the
    /// swatches show.
    public var importedDesignPrefersDarkMode: Bool {
        guard let value = importedDesign?.document.tokens["default_mode"] else { return false }
        return value.trimmingCharacters(in: .whitespaces).lowercased() == "dark"
    }

    /// Colour slots filled from the design file with a value the readability check can't
    /// measure (a named colour, `rgb()`, `oklch()`…), sorted — dark-mode ones (`dark-color-…`)
    /// included. The review step says these weren't checked, so an empty ``contrastFindings``
    /// or ``darkContrastFindings`` isn't read as "all readable".
    public var uncheckedColorSlots: [String] {
        guard let file = importedDesign else { return [] }
        let darkColor = DesignDocumentTokenMapping.darkKeyPrefix + "color-"
        return file.mapping.cssVars
            .filter { key, value in
                (key.hasPrefix("color-") || key.hasPrefix(darkColor))
                    && !DesignDocumentTokenMapping.isCheckableHex(effectiveCSSVars[key] ?? value)
            }
            .map(\.key)
            .sorted()
    }

    /// Unreadable colour pairings in ``effectiveCSSVars`` (#2021) — recomputed from the tokens
    /// on every read, so it tracks theme changes and fixes without any bookkeeping. Advisory:
    /// findings never block ``apply()``.
    public var contrastFindings: [DesignTokenContrastFinding] {
        DesignTokenContrastAudit.findings(for: effectiveCSSVars)
    }

    /// Accepts `finding`'s suggested colour. A no-op when it has none.
    public func fixContrast(_ finding: DesignTokenContrastFinding) {
        recordOverrides(from: DesignTokenContrastAudit.applyingFix(finding, to: effectiveCSSVars))
    }

    /// Unreadable colour pairings in dark mode (#2555): the design's dark colours (its `dark-`
    /// tokens) over the dark palette the site has now, so a file that sets only a dark background
    /// is checked against the dark text the site already has. Only pairings that use a colour the
    /// design sets are listed, and none when it sets no dark colours. Advisory, like
    /// ``contrastFindings``; ``fixAllContrast()`` fixes these too.
    ///
    /// Text links in dark mode read `color-link-dark` (the design's, else the site's), so the
    /// link pairings check that colour on the dark background and surface
    /// (``DesignTokenContrastAudit/darkPairs``); button labels still check `color-primary`, the
    /// dark fill. A site whose dark block has no link colour of its own is checked with the
    /// light pairings, where links read the dark primary.
    public var darkContrastFindings: [DesignTokenContrastFinding] {
        let dark = darkAuditPalette
        guard !dark.designed.isEmpty else { return [] }
        return DesignTokenContrastAudit.findings(for: dark.palette, pairs: dark.pairs).filter {
            dark.designed.contains($0.pair.foregroundToken) || dark.designed.contains($0.pair.backgroundToken)
        }
    }

    /// The dark palette the audit reads — the site's, with the design's dark colours on top, by
    /// their names in the dark block — the names the design sets, and the pairings to check.
    /// `color-link-dark` is a dark-block name already, so it is taken as it is.
    private var darkAuditPalette: (palette: [String: String], designed: Set<String>, pairs: [DesignTokenContrastAudit.Pair]) {
        let prefix = DesignDocumentTokenMapping.darkKeyPrefix
        var designed: [String: String] = [:]
        // The design's dark accent and link colour count only beside dark colours of its own: a
        // built-in theme sets those two alone, for the template's dark palette.
        let hasOwnPalette = DesignApplyService.hasDarkPalette(effectiveCSSVars)
        for (key, value) in effectiveCSSVars where hasOwnPalette && key.hasPrefix(prefix) {
            designed[String(key.dropFirst(prefix.count))] = value
        }
        if hasOwnPalette, let link = effectiveCSSVars["color-link-dark"] {
            designed["color-link-dark"] = link
        }
        let palette = siteDarkPalette.merging(designed) { _, design in design }
        let pairs = palette["color-link-dark"] != nil ? DesignTokenContrastAudit.darkPairs : DesignTokenContrastAudit.pairs
        return (palette, Set(designed.keys), pairs)
    }

    /// Accepts every suggested colour at once, in the light palette and in the dark one.
    public func fixAllContrast() {
        recordOverrides(from: DesignTokenContrastAudit.applyingAllFixes(to: effectiveCSSVars))
        let dark = darkAuditPalette
        guard !dark.designed.isEmpty else { return }
        let prefix = DesignDocumentTokenMapping.darkKeyPrefix
        let fixed = DesignTokenContrastAudit.applyingAllFixes(to: dark.palette, pairs: dark.pairs)
        for (name, value) in fixed where dark.palette[name] != value {
            // The dark link colour is written under its own name; the rest under `dark-` keys.
            tokenOverrides[DesignApplyService.darkSchemeKeys.contains(name) ? name : prefix + name] = value
        }
    }

    private func recordOverrides(from fixed: [String: String]) {
        let current = effectiveCSSVars
        for (key, value) in fixed where current[key] != value {
            tokenOverrides[key] = value
        }
    }

    /// Whether the current step has what it needs to advance — drives the Continue button's
    /// enablement so the view never encodes per-step validation itself.
    public var canContinue: Bool {
        switch step {
        case .pickSource: return source != nil
        case .pickBuiltIn: return selectedBuiltInID != nil
        case .browseFreedesignmd: return selectedFreedesignmdSlug != nil && !isReadingFreedesignmdDesign
        case .pickDesignFile: return designFile.map { !$0.mapping.isEmpty } ?? false
        case .review: return true
        case .applying: return false
        }
    }

    /// Moves to the next step for the chosen source (a no-op when ``canContinue`` is false or
    /// the wizard is already at review/applying). `async` because entering the freedesignmd
    /// branch kicks off the candidate fetch as part of the same transition.
    public func advance() async {
        guard canContinue else { return }
        switch step {
        case .pickSource:
            switch source {
            case .builtIn: step = .pickBuiltIn
            case .freedesignmd:
                step = .browseFreedesignmd
                await loadFreedesignmdCandidates()
            case .designFile:
                step = .pickDesignFile
                if designFile == nil { loadSiteDesignFile() }
            case nil: break
            }
        case .browseFreedesignmd:
            guard let slug = selectedFreedesignmdSlug else { return }
            // A read that failed before is tried again: Back then Continue is how the owner
            // retries, as for the system list (#2292). Only apply() never retries.
            if freedesignmdDesign == nil { freedesignmdReadSlug = nil }
            // Back, or another system, while the file was read: the owner has moved on, and a
            // later Continue runs its own read and moves on by itself.
            guard await readFreedesignmdDesign(slug: slug),
                  step == .browseFreedesignmd, selectedFreedesignmdSlug == slug else { return }
            step = .review
        case .pickBuiltIn, .pickDesignFile:
            step = .review
        case .review, .applying:
            break
        }
    }

    /// Moves to the previous step, retracing the source-dependent branch. Deliberately inert on
    /// the first step and while applying — an in-flight apply can't be backed out of.
    public func back() {
        abandonFreedesignmdRead()
        switch step {
        case .pickBuiltIn, .browseFreedesignmd, .pickDesignFile: step = .pickSource
        case .review:
            switch source {
            case .builtIn: step = .pickBuiltIn
            case .freedesignmd: step = .browseFreedesignmd
            case .designFile: step = .pickDesignFile
            case nil: step = .pickSource
            }
        case .pickSource, .applying: break
        }
    }

    private func loadFreedesignmdCandidates() async {
        // Clear a failure from an earlier try, so Back then Continue really tries again (#2292).
        fetchError = nil
        // Back stays enabled while a load runs, so Back then Continue can start a second load
        // before the first one ends. Only the newest load may write its outcome: an older one that
        // fails late must not show its error over a list that loaded.
        fetchGeneration += 1
        let generation = fetchGeneration
        do {
            let all = try await FreedesignmdCatalog.fetchSystemList(session: session)
            guard generation == fetchGeneration else { return }
            freedesignmdCandidates = Array(FreedesignmdCatalog.rank(all, byKeywordsIn: businessType).prefix(10))
        } catch {
            guard generation == fetchGeneration else { return }
            fetchError = error
        }
    }

    /// Bumped by each ``loadFreedesignmdCandidates()``; see there.
    @ObservationIgnored private var fetchGeneration = 0

    /// The slug whose `DESIGN.md` was last asked for, so a failed read isn't silently retried
    /// at apply — apply must write only what the review step showed.
    @ObservationIgnored private var freedesignmdReadSlug: String?

    /// Bumped by each `readFreedesignmdDesign(slug:)` and by `abandonFreedesignmdRead()`. A
    /// read whose number is no longer current writes nothing when it ends: Back stays enabled
    /// while a file is read, and by then the owner may have picked another source and accepted
    /// readability fixes for it, which a late ``freedesignmdDesign`` would clear.
    @ObservationIgnored private var freedesignmdReadGeneration = 0

    /// Drops a `DESIGN.md` read that is still running, so its result is ignored and the next
    /// Continue reads again. A no-op when no read is running.
    private func abandonFreedesignmdRead() {
        guard isReadingFreedesignmdDesign else { return }
        freedesignmdReadGeneration += 1
        freedesignmdReadSlug = nil
        isReadingFreedesignmdDesign = false
    }

    /// Fetches `slug`'s `DESIGN.md` into ``freedesignmdDesign``. A failure leaves it `nil` and is
    /// not an error the owner sees: the system can still be applied by its description.
    ///
    /// - Returns: `false` when the read was abandoned or overtaken (see
    ///   `freedesignmdReadGeneration`) and wrote nothing; `true` otherwise, including when
    ///   `slug` was already read and nothing was fetched.
    @discardableResult
    private func readFreedesignmdDesign(slug: String) async -> Bool {
        guard freedesignmdReadSlug != slug else { return true }
        freedesignmdReadSlug = slug
        freedesignmdReadGeneration += 1
        let generation = freedesignmdReadGeneration
        isReadingFreedesignmdDesign = true
        let markdown = try? await FreedesignmdCatalog.fetchDesignMarkdown(slug: slug, session: session)
        guard generation == freedesignmdReadGeneration else { return false }
        isReadingFreedesignmdDesign = false
        guard selectedFreedesignmdSlug == slug else { return false }
        useFreedesignmdDesign(markdown: markdown, slug: slug)
        return true
    }

    /// Reads `markdown` as `slug`'s design. Separate from the fetch so tests can give the text
    /// directly.
    func useFreedesignmdDesign(markdown: String?, slug: String) {
        freedesignmdReadSlug = slug
        freedesignmdDesign = markdown.map { DesignFile(fileName: "\(slug).md", markdown: $0, isSiteFile: false) }
    }

    /// Runs the terminal apply for whichever source/selection the wizard holds, landing the
    /// outcome in ``applyResult``. A built-in theme writes its CSS vars via `DesignApplyService`;
    /// a freedesignmd system writes the tokens its `DESIGN.md` maps to (#2555), or records only
    /// its description when that file couldn't be read. A missing selection becomes a failure
    /// result rather than a trap, since the UI's enablement guards could be bypassed
    /// programmatically.
    public func apply() async {
        step = .applying
        switch source {
        case .builtIn:
            guard let theme = selectedBuiltInTheme else {
                applyResult = .failure(.writeFailed(message: "No theme selected to apply.", partiallyWritten: []))
                return
            }
            // A whole design: the dark palette goes back to the template's unless it sets its own.
            let cssVars = DesignApplyService.wholeDesignVars(
                effectiveCSSVars, sourceDirectory: package.sourceURL, theme: theme)
            let input = DesignApplyInput(
                cssVars: cssVars,
                rationaleMarkdown: nil,
                brandSummary: theme.blurb,
                sourceLabel: "Built-in theme: \(theme.name)",
                designContextMarkdown: DesignContextDocument.render(
                    axes: nil, cssVars: DesignApplyService.designContextVars(cssVars, sourceDirectory: package.sourceURL),
                    brandVoicePreamble: BrandVoiceGuidance.preamble(conventions: nil, businessType: businessType),
                    freedesignmdSystem: nil, appliedThemeOrPackID: theme.id
                ),
                productContextMarkdown: ProductContextDocument.render(
                    displayName: SiteConfigValues.siteName(sourceDirectory: package.sourceURL),
                    businessType: businessType,
                    siteType: SiteConfigValues.siteType(sourceDirectory: package.sourceURL),
                    audienceAndIntentNotes: []
                ),
                theme: theme
            )
            await finish(DesignApplyService.apply(input, to: package))
        case .freedesignmd:
            guard let slug = selectedFreedesignmdSlug else {
                applyResult = .failure(.writeFailed(message: "No design system selected to apply.", partiallyWritten: []))
                return
            }
            // Normally read on the way to the review step; a caller that set the slug and jumped
            // there gets it read now. A read that already failed is not retried, so apply never
            // writes tokens the review step didn't show.
            await readFreedesignmdDesign(slug: slug)
            let file = freedesignmdDesign.flatMap { $0.mapping.isEmpty ? nil : $0 }
            // The system's tokens, with any readability fixes; none when its file couldn't be
            // read or held nothing the template uses — then only the description is recorded.
            let cssVars: [String: String] = file == nil
                ? [:] : DesignApplyService.wholeDesignVars(effectiveCSSVars, sourceDirectory: package.sourceURL)
            // The file's own description first; then the catalog list's; otherwise the system
            // page's. `try?` already flattens to `String?` (SE-0230): a fetch failure and a page
            // with no `<meta description>` both get the same fallback below.
            var description = file?.document.description
                ?? freedesignmdCandidates.first { $0.slug == slug }?.summary
            if description == nil {
                description = try? await FreedesignmdCatalog.fetchDescription(slug: slug, session: session)
            }
            let pickedSystem = FreedesignmdSystem(
                slug: slug,
                name: freedesignmdCandidates.first { $0.slug == slug }?.name ?? file?.document.name ?? slug
            )
            // DESIGN.md is rendered from the applied tokens with the system named in its
            // Overview, rather than copied from freedesignmd: the site's file then says what the
            // site does, and Anglesite keeps it in step later.
            let input = DesignApplyInput(
                cssVars: cssVars,
                rationaleMarkdown: nil,
                brandSummary: description ?? "Applied from freedesignmd.com/system/\(slug).",
                sourceLabel: "freedesignmd: \(slug)",
                designContextMarkdown: DesignContextDocument.render(
                    axes: nil, cssVars: DesignApplyService.designContextVars(cssVars, sourceDirectory: package.sourceURL),
                    brandVoicePreamble: BrandVoiceGuidance.preamble(conventions: nil, businessType: businessType),
                    freedesignmdSystem: pickedSystem, appliedThemeOrPackID: nil
                ),
                productContextMarkdown: ProductContextDocument.render(
                    displayName: SiteConfigValues.siteName(sourceDirectory: package.sourceURL),
                    businessType: businessType,
                    siteType: SiteConfigValues.siteType(sourceDirectory: package.sourceURL),
                    audienceAndIntentNotes: []
                )
            )
            await finish(DesignApplyService.apply(input, to: package))
        case .designFile:
            guard let designFile, !designFile.mapping.isEmpty else {
                applyResult = .failure(.writeFailed(message: "No design file selected to apply.", partiallyWritten: []))
                return
            }
            // The file itself becomes the site's DESIGN.md when it came from outside the site,
            // with any readability fixes accepted here written into its own tokens.
            // `DesignApplyService` still writes it only over a missing or generated file, so an
            // owner's hand-written DESIGN.md is never replaced (only its tokens follow the new
            // values). The site's own file gets the same token sync from the service.
            let cssVars = DesignApplyService.wholeDesignVars(effectiveCSSVars, sourceDirectory: package.sourceURL)
            let input = DesignApplyInput(
                cssVars: cssVars,
                rationaleMarkdown: nil,
                brandSummary: designFile.document.description ?? "Applied the design file \(designFile.fileName).",
                sourceLabel: "Design file: \(designFile.document.name ?? designFile.fileName)",
                designContextMarkdown: designFile.isSiteFile
                    ? nil : DesignDocumentSync.updatingExistingTokens(designFile.markdown, to: cssVars)
            )
            await finish(DesignApplyService.apply(input, to: package))
        case nil:
            applyResult = .failure(.writeFailed(message: "No design source selected to apply.", partiallyWritten: []))
        }
    }

    /// Commits what the apply wrote, because a publish leaves out what isn't committed (#2679),
    /// then lands the outcome.
    private func finish(_ result: Result<AppliedDesign, DesignApplyError>) async {
        await SettingsCommitter.commitDesign(result, in: package.sourceURL).value
        applyResult = result
    }
}
