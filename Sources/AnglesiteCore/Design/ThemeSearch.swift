import Foundation
import Observation

/// A theme that an owner chose, with the colors that their words gave to it.
public struct ThemeChoice: Sendable, Equatable {
    /// The ``Theme/id``.
    public var id: String
    /// The colors to change. Empty for a theme as it is.
    public var colors: ThemeColors

    /// Creates a choice.
    public init(id: String, colors: ThemeColors = ThemeColors()) {
        self.id = id
        self.colors = colors
    }
}

/// The search field of the theme chooser. It finds a theme by its name, and by a description such as
/// "an old library in green".
///
/// The search by name answers at once. A text that it can't answer, or that names a color, goes to
/// ``ThemeFinder``, which gives one pick and two others. So does a logo, and then all themes come in
/// the logo's colors.
@MainActor @Observable
public final class ThemeSearch {
    /// What the owner typed.
    public var query = ""
    /// The themes for a description. `nil` until there is an answer.
    public private(set) var suggestion: ThemeSuggestion?
    /// Whether an answer to a description is on its way.
    public private(set) var isLooking = false

    /// Why a logo gives no themes.
    public enum LogoProblem: Sendable {
        /// The file has no picture, or a picture with nothing in it.
        case unreadable
        /// It belongs to a well-known company, team, product or character.
        case wellKnown
    }

    /// A logo that the app has read.
    public struct Logo: Sendable {
        let copy: LogoCopy
        let look: LogoLook
        let finder: ThemeFinder

        /// Creates a logo.
        ///
        /// - Parameters:
        ///   - copy: The app's own copy of the picture.
        ///   - look: What was measured in it.
        ///   - finder: A finder whose model sees the copy.
        public init(copy: LogoCopy, look: LogoLook, finder: ThemeFinder) {
            self.copy = copy
            self.look = look
            self.finder = finder
        }
    }

    /// Copies and measures the owner's picture file. `nil` for a file that it can't read.
    public typealias LogoReader = @Sendable (URL) async -> Logo?

    /// The app's copy of the logo that the themes must fit.
    public var logoURL: URL? { logo?.copy.url }
    /// Why the last logo wasn't taken.
    public private(set) var logoProblem: LogoProblem?
    /// Whether a logo is being read.
    public private(set) var isReadingLogo = false

    private let finder: ThemeFinder?
    private let readLogo: LogoReader?
    private var logo: Logo?
    /// Goes up when a logo that is being read is no longer wanted.
    private var logoGeneration = 0
    /// The theme that the owner had before they typed, or pressed since. A search goes back to it
    /// when it can, and it stays when the words name only colors. A result of the search is not one.
    private var chosenID: String?
    /// Whether there is text in the field, so that ``chosenID`` is known.
    private var isSearching = false
    /// Goes up when an answer that is on its way is no longer wanted.
    private var generation = 0
    /// Whether the owner pressed a theme since they typed, so that no answer replaces it.
    private var isSettled = false
    /// Whether the owner pressed the theme in ``chosenID``, and no answer has chosen another since.
    private var isPressed = false
    /// Whether the owner pressed a theme while the logo was being read.
    private var pressedWhileReading = false
    /// Whether the pressed theme stays chosen when the answer for the logo comes.
    private var keepsPressed = false

    /// Creates a search.
    ///
    /// - Parameters:
    ///   - finder: Reads descriptions. `nil` leaves the search by name.
    ///   - readLogo: Reads logos. `nil` takes none.
    public init(finder: ThemeFinder? = nil, readLogo: LogoReader? = nil) {
        self.finder = finder
        self.readLogo = readLogo
    }

    /// Whether the field also takes a description.
    public var readsDescriptions: Bool { finder != nil }

    /// Whether the chooser also takes a logo.
    public var readsLogos: Bool { readLogo != nil }

    /// The colors for each theme when there is no logo, such as those of an owner's old website.
    public var baseColors = ThemeColors()

    /// The colors that each theme of the chooser gets: the logo's, or ``baseColors``.
    public var colors: ThemeColors { logo?.look.themeColors ?? baseColors }

    /// Whether `choice` is one of the suggested themes.
    public func isSuggested(_ choice: ThemeChoice) -> Bool {
        guard let suggestion, suggestion.colors == choice.colors else { return false }
        return ([suggestion.theme] + suggestion.others).contains { $0.id == choice.id }
    }

    /// Starts again, for another list of themes.
    public func reset() {
        query = ""
        suggestion = nil
        chosenID = nil
        isPressed = false
        keepsPressed = false
        isSearching = false
        removeLogo()
        dropAnswer(settled: false)
    }

    /// Takes the logo in a picture file. Call ``queryDidChange(in:current:)`` when it returns `true`.
    /// A theme that the owner presses before that stays chosen, in the logo's colors.
    ///
    /// - Returns: Whether the themes must fit the logo now. If not, ``logoProblem`` says why, unless
    ///   another logo came meanwhile.
    public func useLogo(_ url: URL) async -> Bool {
        guard let readLogo else { return false }
        logoGeneration += 1
        let asked = logoGeneration
        logoProblem = nil
        pressedWhileReading = false
        isReadingLogo = true
        let read = await readLogo(url)
        let isKnown = await read?.finder.isKnownLogo() ?? false
        guard logoGeneration == asked else { return false }
        isReadingLogo = false
        guard let read, !isKnown else {
            logoProblem = read == nil ? .unreadable : .wellKnown
            pressedWhileReading = false
            return false
        }
        logo = read
        return true
    }

    /// Forgets the logo. Call ``queryDidChange(in:current:)`` after it.
    public func removeLogo() {
        logoGeneration += 1
        isReadingLogo = false
        logoProblem = nil
        logo = nil
        pressedWhileReading = false
    }

    /// Keeps the theme that the owner pressed. An answer that is still on its way is dropped.
    public func didChoose(_ choice: ThemeChoice) {
        chosenID = choice.id
        isPressed = true
        pressedWhileReading = isReadingLogo
        dropAnswer(settled: true)
    }

    private func dropAnswer(settled: Bool) {
        generation += 1
        isLooking = false
        isSettled = settled
    }

    /// Call after each change of ``query`` and of the logo.
    ///
    /// - Parameters:
    ///   - themes: The themes of the chooser.
    ///   - current: The choice until now.
    /// - Returns: The choice from now on: a theme that the search by name shows, as it is or in the
    ///   logo's colors. `nil` when it shows none, or when the field is empty again and nothing was chosen before.
    public func queryDidChange(in themes: [Theme], current: ThemeChoice?) -> ThemeChoice? {
        if !isSearching { chosenID = current?.id }
        isSearching = logo != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        suggestion = nil
        // Words that the owner types while a logo is read are a new question.
        keepsPressed = pressedWhileReading && !isReadingLogo
        pressedWhileReading = false
        dropAnswer(settled: false)
        isLooking = wantsSuggestion(in: themes)
        guard isSearching || chosenID != nil else { return nil }
        return ThemeCatalog.selection(chosenID, in: themes, matching: query).map { ThemeChoice(id: $0.id, colors: colors) }
    }

    /// Finds themes for the description and the logo. The answer is dropped if the owner typed on or pressed a
    /// theme meanwhile.
    ///
    /// - Parameter themes: The themes of the chooser.
    /// - Returns: The pick, or `nil` when the choice stays as it is.
    public func findSuggestion(in themes: [Theme]) async -> ThemeChoice? {
        guard let finder = logo?.finder ?? finder, suggestion == nil, !isSettled, wantsSuggestion(in: themes) else { return nil }
        let asked = generation
        isLooking = true
        let chosen = themes.first { $0.id == chosenID }
        var found = await finder.suggestion(for: query, current: chosen, logo: logo?.look)
        guard !Task.isCancelled, generation == asked else { return nil }
        isLooking = false
        if let chosen, isPressed, keepsPressed || finder.namesOnlyColors(query) {
            found = found?.startingWith(chosen)
        } else if let found, found.theme.id != chosenID {
            isPressed = false
        }
        suggestion = found
        return found.map { ThemeChoice(id: $0.theme.id, colors: $0.colors) }
    }

    /// Whether the text needs more than the search by name.
    private func wantsSuggestion(in themes: [Theme]) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if logo != nil, text.isEmpty { return true }
        guard let finder = logo?.finder ?? finder, text.count >= 3 else { return false }
        return finder.namesColors(text) || ThemeCatalog.sections(of: themes, matching: text).isEmpty
    }
}

// Gated on canImport: ImageIO exists only on Apple platforms (cross-platform port design §5).
#if canImport(ImageIO)
extension ThemeSearch {
    /// The search for this Mac: it reads descriptions, and logos too.
    ///
    /// - Parameters:
    ///   - catalog: The themes, as read from the template.
    ///   - siteID: The site that the search is for.
    ///   - siteDirectory: The site's source folder, or the folder that a new site goes into.
    ///   - copyLogo: Copies the picture in an owner's file into the temporary folder. It can take a
    ///     while, so it doesn't run on the main thread. `nil` for a file with no picture.
    ///   - log: Where a swallowed failure leaves a trace.
    public static func onThisMac(
        catalog: ThemeCatalog, siteID: String, siteDirectory: URL,
        copyLogo: @escaping @Sendable (URL) -> LogoCopy?, log: @escaping @Sendable (String) async -> Void
    ) -> ThemeSearch {
        guard let finder = ThemeFinder.onThisMac(
            catalog: catalog, siteID: siteID, siteDirectory: siteDirectory, log: log) else { return ThemeSearch() }
        return ThemeSearch(finder: finder) { file in
            await Task.detached {
                guard let copy = copyLogo(file), let look = LogoLook.measure(contentsOf: copy.url),
                      let finder = ThemeFinder.onThisMac(
                        catalog: catalog, siteID: siteID, siteDirectory: siteDirectory, logoURL: copy.url, log: log)
                else { return nil }
                return Logo(copy: copy, look: look, finder: finder)
            }.value
        }
    }
}
#endif
