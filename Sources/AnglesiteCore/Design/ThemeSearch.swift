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
/// ``ThemeFinder``, which gives one pick and two others.
@MainActor @Observable
public final class ThemeSearch {
    /// What the owner typed.
    public var query = ""
    /// The themes for a description. `nil` until there is an answer.
    public private(set) var suggestion: ThemeSuggestion?
    /// Whether an answer to a description is on its way.
    public private(set) var isLooking = false

    private let finder: ThemeFinder?
    /// The theme that the owner had before they typed, or pressed since. A search goes back to it
    /// when it can, and it stays when the words name only colors. A result of the search is not one.
    private var chosenID: String?
    /// Whether there is text in the field, so that ``chosenID`` is known.
    private var isSearching = false
    /// Goes up when an answer that is on its way is no longer wanted.
    private var generation = 0
    /// Whether the owner pressed a theme since they typed, so that no answer replaces it.
    private var isSettled = false

    /// Creates a search.
    ///
    /// - Parameter finder: Reads descriptions. `nil` leaves the search by name.
    public init(finder: ThemeFinder? = nil) {
        self.finder = finder
    }

    /// Whether the field also takes a description.
    public var readsDescriptions: Bool { finder != nil }

    /// Starts again, for another list of themes.
    public func reset() {
        query = ""
        suggestion = nil
        chosenID = nil
        isSearching = false
        dropAnswer(settled: false)
    }

    /// Keeps the theme that the owner pressed. An answer that is still on its way is dropped.
    public func didChoose(_ choice: ThemeChoice) {
        chosenID = choice.id
        dropAnswer(settled: true)
    }

    private func dropAnswer(settled: Bool) {
        generation += 1
        isLooking = false
        isSettled = settled
    }

    /// Call after each change of ``query``.
    ///
    /// - Parameters:
    ///   - themes: The themes of the chooser.
    ///   - current: The choice until now.
    /// - Returns: The choice from now on: a theme that the search by name shows, as it is. `nil` when
    ///   it shows none, or when the field is empty again and nothing was chosen before.
    public func queryDidChange(in themes: [Theme], current: ThemeChoice?) -> ThemeChoice? {
        if !isSearching { chosenID = current?.id }
        isSearching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        suggestion = nil
        dropAnswer(settled: false)
        isLooking = wantsSuggestion(in: themes)
        guard isSearching || chosenID != nil else { return nil }
        return ThemeCatalog.selection(chosenID, in: themes, matching: query).map { ThemeChoice(id: $0.id) }
    }

    /// Finds themes for the description. The answer is dropped if the owner typed on or pressed a
    /// theme meanwhile.
    ///
    /// - Parameter themes: The themes of the chooser.
    /// - Returns: The pick, or `nil` when the choice stays as it is.
    public func findSuggestion(in themes: [Theme]) async -> ThemeChoice? {
        guard let finder, suggestion == nil, !isSettled, wantsSuggestion(in: themes) else { return nil }
        let asked = generation
        isLooking = true
        let found = await finder.suggestion(for: query, current: themes.first { $0.id == chosenID })
        guard !Task.isCancelled, generation == asked else { return nil }
        isLooking = false
        suggestion = found
        return found.map { ThemeChoice(id: $0.theme.id, colors: $0.colors) }
    }

    /// Whether the text needs more than the search by name.
    private func wantsSuggestion(in themes: [Theme]) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let finder, text.count >= 3 else { return false }
        return finder.namesColors(text) || ThemeCatalog.sections(of: themes, matching: text).isEmpty
    }
}
