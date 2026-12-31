import Foundation

/// A theme for an owner's words, with two others to choose from.
public struct ThemeSuggestion: Sendable, Equatable {
    /// The pick, with the colors that the words ask for.
    public let theme: Theme
    /// Other themes that fit, with the same colors.
    public let others: [Theme]
    /// The colors that the words ask for, before the theme made them readable.
    public let colors: ThemeColors
}

/// Finds the theme that fits an owner's description, such as "a concert hall at night: dark wood,
/// brass and red velvet".
///
/// The answer is a theme that the app has, with colors from ``ThemeWordList``. No CSS is written.
/// The words are searched on each Mac. Where Apple Intelligence is on, the on-device model picks
/// from the same lists, so it also reads other languages and words that aren't in them.
public struct ThemeFinder: Sendable {
    /// Picks up to `limit` of `options` that fit `prompt`, best first.
    public typealias Chooser = EffectClosestMatcher.Chooser

    /// The most themes to show: the pick and two others.
    public static let limit = 3
    /// How many words of each theme the model reads: the first ones, which are the most typical.
    /// All the words of 31 themes are too much for its window. The word search reads them all.
    static let wordsInQuestion = 14
    /// The longest description sent to the model, whose whole window is small.
    static let maximumDescriptionLength = 300

    private let themes: [Theme]
    private let words: ThemeWordList
    private let choose: Chooser?
    private let log: @Sendable (String) async -> Void

    /// Creates a finder.
    ///
    /// - Parameters:
    ///   - catalog: The themes. A retired theme, a pack, and a theme that `words` doesn't
    ///     describe are never suggested.
    ///   - words: The words for looks, colors and pages.
    ///   - choose: Asks the model. `nil` leaves the word search on its own.
    ///   - log: Where a swallowed failure leaves a trace. Production passes the Debug pane's log.
    public init(
        catalog: ThemeCatalog, words: ThemeWordList, choose: Chooser?,
        log: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        let offered = catalog.offeredForExistingSite
        self.themes = words.looks.compactMap { look in offered.first { $0.id == look.id } }
        self.words = words
        self.choose = choose
        self.log = log
    }

    /// The theme that fits `description`.
    ///
    /// - Parameters:
    ///   - description: What the owner typed.
    ///   - current: The theme that the owner has. It stays when the words name only colors. With
    ///     `nil`, such words give the first themes of the list in these colors.
    /// - Returns: `nil` when nothing fits, or when the request was cancelled.
    public func suggestion(for description: String, current: Theme? = nil) async -> ThemeSuggestion? {
        let text = String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumDescriptionLength))
        guard !text.isEmpty else { return nil }
        // The model is not asked about a look when there is none in the text: it can answer all the same.
        let onlyColors = words.namesOnlyColors(text)
        var ids = onlyColors && current != nil ? [] : words.looks(in: text)
        var colors = words.colors(in: text)
        var page = words.pages(in: text).first
        if let choose, !onlyColors {
            do {
                ids = try await pickThemes(for: text, choose: choose) + ids
                // A color that the owner names needs no interpretation.
                if colors.isEmpty { colors = try await pickColors(for: text, choose: choose) }
                if page == nil { page = try await pickPage(for: text, choose: choose) }
            } catch is CancellationError {
                return nil
            } catch {
                // The framework may wrap a cancellation in an error of its own.
                guard !Task.isCancelled else { return nil }
                await log("couldn't ask the model for a theme: \(error)")
            }
        }

        let wanted = ThemeColors(
            main: colors.first?.hex, accent: colors.dropFirst().first?.hex, paper: page?.paper, night: page?.night)
        var seen = Set<String>()
        var fitting = ids.filter { seen.insert($0).inserted }.compactMap { id in themes.first { $0.id == id } }
        if fitting.isEmpty, !wanted.isEmpty { fitting = current.map { [$0] } ?? themes }
        guard let first = fitting.first else { return nil }
        return ThemeSuggestion(
            theme: first.recolored(wanted),
            others: fitting.dropFirst().prefix(Self.limit - 1).map { $0.recolored(wanted) },
            colors: wanted)
    }

    /// Whether `text` names a color or a kind of page, so that it says more than a theme's name.
    func namesColors(_ text: String) -> Bool {
        !words.colors(in: text).isEmpty || !words.pages(in: text).isEmpty
    }

    // MARK: - The questions for the model

    private func pickThemes(for text: String, choose: Chooser) async throws -> [String] {
        let list = themes.map { theme in
            let look = words.looks.first { $0.id == theme.id }?.words.prefix(Self.wordsInQuestion) ?? []
            return "\(theme.id): \(theme.name). \(look.joined(separator: ", "))"
        }
        return try await ask(
            """
            An owner describes how a website must look. The text can be in any language. Choose the \
            themes whose letters, shapes and mood are closest, best first. The colors don't matter: \
            they can change. When the text names a company, a film or a person, think only of the \
            general look. Choose none if the text says nothing about a look, a mood or a place.
            """,
            list: list, text: text, options: themes.map(\.id), limit: Self.limit, choose: choose)
    }

    private func pickColors(for text: String, choose: Chooser) async throws -> [ThemeWordList.NamedColor] {
        let names = try await ask(
            """
            An owner describes how a website must look. The text can be in any language. Choose the \
            color for the links and buttons, then one for small accents. Choose none if the text \
            says nothing about color, a place, a material or a time of day.
            """,
            list: words.colors.map { "\($0.name): \($0.phrases.dropFirst().joined(separator: ", "))" },
            text: text, options: words.colors.map(\.name), limit: 2, choose: choose)
        return names.compactMap { name in words.colors.first { $0.name == name } }
    }

    private func pickPage(for text: String, choose: Chooser) async throws -> ThemeWordList.Page? {
        let names = try await ask(
            """
            An owner describes how a website must look. The text can be in any language. Choose the \
            background of the pages, by day and by night. Choose none if the text doesn't point to one.
            """,
            list: words.pages.map { "\($0.name): \($0.phrases.joined(separator: ", "))" },
            text: text, options: words.pages.map(\.name), limit: 1, choose: choose)
        return names.first.flatMap { name in words.pages.first { $0.name == name } }
    }

    private func ask(
        _ question: String, list: [String], text: String, options: [String], limit: Int, choose: Chooser
    ) async throws -> [String] {
        let answer = try await choose(
            """
            \(question)

            The list:
            \(list.joined(separator: "\n"))

            The owner's text:
            \(text)
            """, options, limit)
        // The chooser runs to its end when the owner types on, so stop here: requests share one queue.
        try Task.checkCancellation()
        return answer
    }
}

extension ThemeFinder {
    /// The finder for this Mac: with the on-device model where Apple Intelligence can answer and
    /// the assistant is on, and with the word search alone everywhere else.
    ///
    /// - Parameters:
    ///   - catalog: The themes, as read from the template.
    ///   - siteID: The site that the request is for.
    ///   - siteDirectory: The site's source folder, or the folder that a new site goes into.
    ///   - log: Where a swallowed failure leaves a trace.
    /// - Returns: `nil` when the template has no word list, as one from an older version.
    public static func onThisMac(
        catalog: ThemeCatalog, siteID: String, siteDirectory: URL, log: @escaping @Sendable (String) async -> Void
    ) -> ThemeFinder? {
        guard let template = catalog.themes.first?.templateURL,
              let words = try? ThemeWordList.load(templateDirectory: template) else { return nil }
        return ThemeFinder(
            catalog: catalog, words: words,
            choose: EffectClosestMatcher.onDeviceChooser(siteID: siteID, siteDirectory: siteDirectory), log: log)
    }
}
