import Foundation

/// The theme that an owner asks for in their own words, for a site that exists. The chat and Siri
/// both use it, so the same words give the same theme in both.
///
/// The words can be a theme's name, a name with a color such as "Glassmorphism in purple", a color
/// alone, or a description such as "an old library in green".
public struct ThemeRequest: Sendable {
    /// A theme for the owner's words.
    public struct Answer: Sendable, Equatable {
        /// The theme, with the colors that the words ask for.
        public let theme: Theme
        /// Whether the theme has other colors than its own.
        public let hasNewColors: Bool

        /// The question before the theme goes onto the site.
        public func question(siteName: String) -> String {
            "Apply the \(theme.name) theme\(hasNewColors ? ", in colors that fit your words," : "") to \(siteName)?"
        }

        /// What the owner reads about the theme before they accept it.
        public var summary: String {
            hasNewColors ? "\(theme.blurb) The colors fit your words." : theme.blurb
        }

        /// The reply when the theme is on the site, or when that failed.
        public func reply(for result: Result<AppliedDesign, DesignApplyError>) -> String {
            let reply = SetupThemeArguments.reply(for: result, themeName: theme.name)
            guard hasNewColors, case .success = result else { return reply }
            return "\(reply) The colors fit your words."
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
    ///   - sourceDirectory: The site's `Source/` folder, which says what theme the site has.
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

    /// The theme for the owner's words.
    ///
    /// A name wins over a description, also next to a color. A color alone keeps the site's theme. When
    /// the site has none that the app knows, a color alone gives nothing, because a guess would replace
    /// the whole look.
    ///
    /// - Returns: `nil` when nothing fits.
    public func answer(to words: String) async -> Answer? {
        if let theme = catalog.themeForExistingSite(named: words) { return Answer(theme: theme, hasNewColors: false) }
        guard let finder else { return nil }
        if let (named, rest) = finder.namedTheme(in: words) {
            guard finder.namesOnlyColors(rest) else { return Answer(theme: named, hasNewColors: false) }
            return Self.answer(await finder.suggestion(for: rest, current: named))
        }
        let current = currentTheme
        if current == nil, finder.namesOnlyColors(words) { return nil }
        return Self.answer(await finder.suggestion(for: words, current: current))
    }

    /// The reply to words that give no theme. It names every theme that the owner can have.
    public var unknownReply: String {
        let names = catalog.offeredForExistingSite.map(\.name).joined(separator: ", ")
        let hint = finder == nil ? "" : " Describe the look, such as “an old library in green”, or say a name."
        return "I don't recognize that theme.\(hint) Available themes: \(names)."
    }

    private static func answer(_ suggestion: ThemeSuggestion?) -> Answer? {
        suggestion.map { Answer(theme: $0.theme, hasNewColors: !$0.colors.isEmpty) }
    }

    /// The theme that the site has: the last one applied, or the one that the site started with.
    /// `nil` for a design of the owner's own and for a ready-made design.
    private var currentTheme: Theme? {
        let document = sourceDirectory.appendingPathComponent(DesignApplyService.designContextRelativePath)
        let id: String?
        if let markdown = try? String(contentsOf: document, encoding: .utf8) {
            id = DesignContextDocument.appliedThemeOrPackID(in: markdown)
        } else {
            let config = try? String(contentsOf: sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
            id = config.flatMap { SiteConfigFile.value(forKey: "THEME", in: $0) }
        }
        return id.flatMap { catalog.theme(id: $0) }.flatMap { $0.pack == nil ? $0 : nil }
    }
}
