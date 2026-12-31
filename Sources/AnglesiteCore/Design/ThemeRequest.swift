import Foundation

/// The look that an owner asks for in their own words, for a site that exists. The chat and Siri
/// both use it, so the same words give the same look in both.
///
/// The words can be a theme's name, a name with a color such as "Glassmorphism in purple", a color
/// alone, or a description such as "an old library in green".
public struct ThemeRequest: Sendable {
    /// What the owner's words ask for.
    public enum Answer: Sendable, Equatable {
        /// A theme, and whether it has the colors of the words in place of its own.
        case theme(Theme, hasNewColors: Bool)
        /// Other colors for the look that the site has: the template values that change.
        case colors([String: String])

        /// The question before the site changes.
        public func question(siteName: String) -> String {
            switch self {
            case .theme(let theme, let hasNewColors):
                "Apply the \(theme.name) theme\(hasNewColors ? ", in colors that fit your words," : "") to \(siteName)?"
            case .colors:
                "Change only the colors of \(siteName), to fit your words?"
            }
        }

        /// What the owner reads before they accept it.
        public var summary: String {
            switch self {
            case .theme(let theme, let hasNewColors):
                hasNewColors ? "\(theme.blurb) The colors fit your words." : theme.blurb
            case .colors:
                "The colors fit your words."
            }
        }

        /// The kind of suggestion card that shows it.
        public var proposalKind: AssistantProposal.Kind {
            switch self {
            case .theme(let theme, _): .theme(name: theme.name)
            case .colors: .siteColors
            }
        }

        /// The reply when the change is on the site, or when that failed.
        public func reply(for result: Result<AppliedDesign, DesignApplyError>) -> String {
            switch (self, result) {
            case (.theme(let theme, hasNewColors: true), .success):
                "\(SetupThemeArguments.reply(for: result, themeName: theme.name)) The colors fit your words."
            case (.theme(let theme, _), _):
                SetupThemeArguments.reply(for: result, themeName: theme.name)
            case (.colors, .success):
                "Changed the site's colors to fit your words. The fonts and shapes are the same."
            case (.colors, _):
                SetupThemeArguments.reply(for: result, themeName: "the new colors")
            }
        }

        /// The change for ``DesignApplyService``.
        ///
        /// - Parameter sourceDirectory: The site's `Source/` folder.
        public func input(sourceDirectory: URL) -> DesignApplyInput {
            let theme: Theme
            switch self {
            case .theme(let chosen, _): theme = chosen
            case .colors(let vars):
                // A small edit, as in Design Settings: no new design, so no entry in the brand log.
                return DesignApplyInput(
                    cssVars: vars, rationaleMarkdown: nil, brandSummary: "Changed the site's colors.",
                    sourceLabel: "Site colors", recordsBrandEntry: false)
            }
            let businessType = SiteBusinessType.read(sourceDirectory: sourceDirectory)
            // A whole design: the dark palette goes back to the template's (#2555).
            let cssVars = DesignApplyService.wholeDesignVars(
                DesignTokenWriter.templateCSSVars(for: theme), sourceDirectory: sourceDirectory, theme: theme)
            return DesignApplyInput(
                cssVars: cssVars,
                rationaleMarkdown: nil,
                brandSummary: theme.blurb,
                sourceLabel: "Built-in theme: \(theme.name)",
                designContextMarkdown: DesignContextDocument.render(
                    axes: nil, cssVars: DesignApplyService.designContextVars(cssVars, sourceDirectory: sourceDirectory),
                    brandVoicePreamble: BrandVoiceGuidance.preamble(conventions: nil, businessType: businessType),
                    freedesignmdSystem: nil, appliedThemeOrPackID: theme.id
                ),
                productContextMarkdown: ProductContextDocument.render(
                    displayName: SiteConfigValues.siteName(sourceDirectory: sourceDirectory),
                    businessType: businessType,
                    siteType: SiteConfigValues.siteType(sourceDirectory: sourceDirectory),
                    audienceAndIntentNotes: []
                ),
                theme: theme
            )
        }
    }

    private let catalog: ThemeCatalog
    private let finder: ThemeFinder?
    private let sourceDirectory: URL

    /// Creates a request.
    ///
    /// - Parameters:
    ///   - catalog: The themes.
    ///   - finder: Reads descriptions. `nil` leaves the names.
    ///   - sourceDirectory: The site's `Source/` folder, whose colors a color alone changes.
    public init(catalog: ThemeCatalog, finder: ThemeFinder?, sourceDirectory: URL) {
        self.catalog = catalog
        self.finder = finder
        self.sourceDirectory = sourceDirectory
    }

    /// The request for this Mac: with the on-device model where Apple Intelligence can answer and the
    /// assistant is on, and with the word search alone everywhere else.
    ///
    /// - Parameters:
    ///   - catalog: The themes, as read from the template.
    ///   - siteID: The site that the request is for.
    ///   - sourceDirectory: The site's `Source/` folder.
    public static func onThisMac(catalog: ThemeCatalog, siteID: String, sourceDirectory: URL) -> ThemeRequest {
        let finder = ThemeFinder.onThisMac(
            catalog: catalog, siteID: siteID, siteDirectory: sourceDirectory,
            log: { await LogCenter.shared.append(source: "themes", stream: .stderr, text: $0) })
        return ThemeRequest(catalog: catalog, finder: finder, sourceDirectory: sourceDirectory)
    }

    /// The change that the owner's words ask for.
    ///
    /// A name wins over a description, also next to a color. A color alone changes only the colors that
    /// the site has now, whatever design they come from.
    ///
    /// - Returns: `nil` when nothing fits.
    public func answer(to words: String) async -> Answer? {
        if let theme = catalog.themeForExistingSite(named: words) { return .theme(theme, hasNewColors: false) }
        guard let finder else { return nil }
        if let (named, rest) = finder.namedTheme(in: words) {
            guard finder.namesOnlyColors(rest), let found = await finder.suggestion(for: rest, current: named) else {
                return .theme(named, hasNewColors: false)
            }
            return .theme(found.theme, hasNewColors: true)
        }
        // A model would answer all the same, and its theme would have no reason.
        guard !finder.saysNothing(words) else { return nil }
        let css = (try? String(
            contentsOf: sourceDirectory.appendingPathComponent(DesignApplyService.globalCSSRelativePath),
            encoding: .utf8)) ?? ""
        let site = Theme(
            id: Self.siteID, name: "", blurb: "", swatch: [], cssVars: DesignApplyService.siteVars(in: css))
        guard let found = await finder.suggestion(for: words, current: site) else { return nil }
        guard found.theme.id == Self.siteID else { return .theme(found.theme, hasNewColors: !found.colors.isEmpty) }
        let changed = Self.changes(from: site, to: found)
        return changed.isEmpty ? nil : .colors(changed)
    }

    /// The id of the site's own look, which no theme has.
    private static let siteID = "\u{0}site"

    /// The values of the site that get another color. A page that keeps its ground keeps its text too, and a
    /// name that the site's stylesheet doesn't have stays out of it.
    private static func changes(from site: Theme, to found: ThemeSuggestion) -> [String: String] {
        let pageNames: Set = ["color-background", "color-surface", "color-text", "color-text-muted"]
        let prefix = DesignDocumentTokenMapping.darkKeyPrefix
        return found.theme.cssVars.filter { key, value in
            guard let own = site.cssVars[key], own.lowercased() != value.lowercased() else { return false }
            let isDark = key.hasPrefix(prefix)
            let isPage = pageNames.contains(isDark ? String(key.dropFirst(prefix.count)) : key)
            return !isPage || (isDark ? found.colors.night : found.colors.paper) != nil
        }
    }

    /// The reply to words that give no theme. It names every theme that the owner can have.
    public var unknownReply: String {
        let names = catalog.offeredForExistingSite.map(\.name).joined(separator: ", ")
        let hint = finder == nil ? "" : " Describe the look, such as “an old library in green”, or say a name."
        return "I don't recognize that theme.\(hint) Available themes: \(names)."
    }
}
