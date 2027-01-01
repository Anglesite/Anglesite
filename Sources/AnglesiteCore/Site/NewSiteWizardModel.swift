import AnglesiteSiteModel
import Foundation
import Observation

/// Observable state behind the New Site window (#1071): what the site is for, its theme, Untitled
/// naming, and scaffold progress. All rules (when Create is enabled, what the site is named,
/// when the finished site may open) live here rather than in the views, so they can be
/// unit-tested without SwiftUI.
///
/// The window asks two questions, each with an answer already chosen: which starter, and which
/// theme. Name ("Untitled"), save location (the sites root), domain (deferred to publish), and
/// homepage content (the template's placeholder copy) are all defaulted, not asked.
@MainActor
@Observable
public final class NewSiteWizardModel {
    /// What the window shows.
    public enum Step: Int, CaseIterable {
        /// The starters: what the site is for.
        case chooser
        /// The themes: how the site looks. A ready-made design has a look of its own, so it skips this.
        case theme
        /// Terminal step while ``NewSiteWizardModel/build(using:)`` runs; ``canCreate`` is
        /// always `false` here.
        case building
    }

    /// A row of the sidebar.
    public enum Category: Hashable, Sendable {
        /// The blank site.
        case blank
        /// A ``SiteKindCatalog/Starter``, by its id.
        case starter(String)
        /// The newsroom. It is a row of its own because it has no kinds: its articles come from EmDash.
        case newsroom
    }

    /// What the owner starts with.
    public enum Choice: Hashable, Sendable {
        /// The blank site.
        case blank
        /// A ``SiteKind``, by its id. The site starts with that kind's pages.
        case kind(String)
        /// A ready-made design with pages of its own, by the id of its ``Theme``.
        case design(String)
        /// An EmDash site, for several writers who work in a browser. The only choice that makes one.
        case newsroom
    }

    /// The step currently shown. Mutated only by ``showThemes()``, ``back()`` and ``build(using:)``.
    public private(set) var step: Step = .chooser
    /// The answers handed to the scaffolder at build time. The owner sets the theme and the starter,
    /// which also decides the site kind; everything else keeps the Untitled defaults from init.
    public var draft: NewSiteDraft
    /// Every ``SiteScaffolder/ScaffoldStep`` emitted so far, in order — the Building step's
    /// live checklist. Append-only; never trimmed, so warnings stay visible after completion.
    public private(set) var progress: [SiteScaffolder.ScaffoldStep] = []
    /// The `.failed` step, if any — kept separately from ``progress`` so the UI can branch on
    /// "the build died" without re-scanning the whole stream.
    public private(set) var fatal: SiteScaffolder.ScaffoldStep?
    /// The new site's registered id once scaffolding reaches `.done`; `nil` until then (or on
    /// failure). Gate opening the site on ``didCompleteCleanly``, not just this being non-nil.
    public private(set) var completedSiteID: String?

    /// The full theme set that ``themes`` and the ready-made designs come from; not shown directly.
    public let catalog: ThemeCatalog

    /// The kinds of site that have pages to start with.
    private let kinds: [SiteKind]
    /// The word search over the kinds that are offered; `nil` when the app has none.
    private let kindCatalog: SiteKindCatalog?
    /// Reads the owner's words with the on-device model; `nil` where there is none.
    private let kindFinder: SiteKindFinder?

    /// The sidebar's starters, in the catalog's order: each one that has something to offer.
    public let starters: [SiteKindCatalog.Starter]

    /// The ready-made designs that a starter offers after its kinds, by the starter's id.
    private nonisolated static let designs = [
        "digital": ["astrowind"], "organization": ["astroplate"], "personal": ["starfolio", "cactus", "astropaper"],
    ]

    /// What owners type when they look for the newsroom. "Team" isn't here: a few people who share
    /// the work are not a newsroom.
    private nonisolated static let newsroomWords = [
        "news", "newsroom", "newspaper", "magazine", "journalism", "journalist", "reporter", "emdash",
    ]

    /// For a newsroom: connect an EmDash install the owner already has (#2106) rather than set up
    /// a new one. Ignored for any other site.
    public var connectsExistingEmDash = false {
        // Switching away forgets the last look, so switching back searches afresh.
        didSet { if !connectsExistingEmDash { emdashSearch.reset() } }
    }
    /// The search for those installs, and the owner's pick.
    public let emdashSearch: EmDashInstallSearch

    /// The selected row of the sidebar.
    public private(set) var category: Category = .blank
    /// What the owner starts with. Starts on the blank site.
    public private(set) var choice: Choice = .blank
    /// The owner's words in the search field. A search looks in every starter and chooses its best
    /// result, so that Return takes it. It never chooses the newsroom, which can't be changed later:
    /// the owner has to press that one.
    public var query = "" {
        didSet {
            // A text field can write the same text again, which must not undo a click on another result.
            guard query != oldValue else { return }
            foundKinds = []
            dropKinds(settled: false)
            isReadingWords = wantsKinds
            // Words from Siri can come while the newsroom is open. They ask for another starter.
            if isSearching, choice == .newsroom { take(.blank) }
            let choices = choices
            if isSearching || !choices.contains(choice), let first = choices.first(where: { $0 != .newsroom }) {
                take(first)
            }
        }
    }
    /// The kinds that the model found for the owner's words, best first.
    private var foundKinds: [String] = []
    /// Whether the model is reading the owner's words.
    public private(set) var isReadingWords = false
    /// Goes up when an answer that is on its way is no longer wanted.
    private var wordsGeneration = 0
    /// Whether the owner pressed a card since they typed, so that no answer replaces it.
    private var isSettled = false
    private var isSearching: Bool { !query.allSatisfy(\.isWhitespace) }

    /// The search field over the themes, which also takes a description of one.
    public let themeSearch: ThemeSearch

    /// The chosen theme with its colors. `nil` when nothing is chosen.
    public var themeChoice: ThemeChoice? {
        get { draft.themeID.isEmpty ? nil : ThemeChoice(id: draft.themeID, colors: draft.themeColors) }
        set { chooseTheme(id: newValue?.id ?? "", colors: newValue?.colors ?? ThemeColors()) }
    }

    /// Creates the model with a fully-defaulted Untitled draft.
    ///
    /// - Parameters:
    ///   - catalog: The full theme set, with the ready-made designs.
    ///   - kindCatalog: The starters and their kinds. `nil` leaves the blank site alone.
    ///   - kindsWithPages: The ids of the kinds that the app has pages for
    ///     (``StarterPages/kinds(of:templateDirectory:)``). No other kind is offered.
    ///   - makeKindFinder: Makes the finder that reads the owner's words, for the kinds that are
    ///     offered. `nil` leaves the word search alone.
    ///   - isNameTaken: Availability check for a candidate display name (e.g. "Untitled 2").
    ///     The caller decides what "taken" means — the launcher checks both the recents
    ///     registry and the sites root on disk. Non-escaping: consulted only here, at init.
    ///   - emdashSearch: The search behind "Connect One I Already Have" for an EmDash site
    ///     (#2106). Tests inject one with stubbed sources.
    ///   - themeSearch: The search field over the themes. The default one finds names only.
    public init(
        catalog: ThemeCatalog,
        kindCatalog: SiteKindCatalog? = nil,
        kindsWithPages: Set<String> = [],
        makeKindFinder: ((SiteKindCatalog) -> SiteKindFinder)? = nil,
        isNameTaken: (String) -> Bool,
        emdashSearch: EmDashInstallSearch = EmDashInstallSearch(),
        themeSearch: ThemeSearch = ThemeSearch()
    ) {
        self.catalog = catalog
        self.themeSearch = themeSearch
        let offered = kindCatalog?.offering(kindsWithPages)
        self.kindCatalog = offered
        kindFinder = offered.flatMap { makeKindFinder?($0) }.flatMap { $0.hasModel ? $0 : nil }
        let kinds = offered?.kinds ?? []
        self.kinds = kinds
        starters = kindCatalog?.starters.filter { starter in
            kinds.contains { $0.starter == starter.id } || !Self.designs(of: starter.id, in: catalog).isEmpty
        } ?? []
        self.emdashSearch = emdashSearch
        let name = Self.untitledName(isTaken: isNameTaken)
        // headline "" on purpose (overriding NewSiteDraft's default of `name`): the scaffolder
        // skips the homepage write for a contentless draft, leaving the template's placeholder
        // copy for the owner to edit in the preview (#1071).
        var draft = NewSiteDraft(siteType: .blank, name: name,
                                 saveFileName: "\(name).anglesite", headline: "")
        draft.themeID = Self.defaultThemeID(in: catalog)
        self.draft = draft
    }

    /// First free name in "Untitled", "Untitled 2", "Untitled 3", … — the Mac document
    /// convention. Not localized: AnglesiteCore has no string catalog (app-target only).
    static func untitledName(isTaken: (String) -> Bool) -> String {
        for n in 1...9999 {
            let candidate = n == 1 ? "Untitled" : "Untitled \(n)"
            if !isTaken(candidate) { return candidate }
        }
        // 9999 collisions means something is systematically wrong; fall back to a unique name
        // rather than looping forever.
        return "Untitled \(UUID().uuidString.prefix(8))"
    }

    /// Gate for Next and Create (and double-click): a real catalog theme is selected, no build is
    /// running, and an EmDash site connecting to an existing install has one picked that can be
    /// connected.
    public var canCreate: Bool {
        guard step != .building, catalog.theme(id: draft.themeID) != nil else { return false }
        // A search with no result hides the choice.
        if step == .chooser, !choices.contains(choice) { return false }
        return emdashInstallToConnect != nil || !connectsToExistingInstall
    }

    /// Whether this build connects an existing EmDash install.
    public var connectsToExistingInstall: Bool { choice == .newsroom && connectsExistingEmDash }

    /// The install the build will connect, when it connects one.
    public var emdashInstallToConnect: EmDashInstall? {
        connectsToExistingInstall ? emdashSearch.connectableSelection : nil
    }

    // MARK: - Starters

    /// What the owner can start with, below the sidebar's selection: the kinds, then the ready-made
    /// designs. While there is a search, the matches from every starter, best first, and the newsroom
    /// last.
    public var choices: [Choice] {
        if isSearching {
            let words = (kindCatalog?.kinds(typing: query) ?? []).map(\.id)
            let found = foundKinds + words.filter { !foundKinds.contains($0) }
            let named = starters.flatMap { Self.designs(of: $0.id, in: catalog) }
                .filter { $0.name.localizedStandardContains(query.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return found.map(Choice.kind) + named.map { .design($0.id) } + (isNewsroomTyped ? [.newsroom] : [])
        }
        switch category {
        case .blank: return [.blank]
        case .newsroom: return [.newsroom]
        case .starter(let id):
            return kinds.filter { $0.starter == id }.map { .kind($0.id) }
                + Self.designs(of: id, in: catalog).map { .design($0.id) }
        }
    }

    /// Whether the search has a word for the newsroom, or its last word can become one.
    private var isNewsroomTyped: Bool {
        let words = PlainWords.words(in: query)
        if words.contains(where: Self.newsroomWords.contains) { return true }
        guard let last = words.last, last.count >= 4, query.last?.isLetter == true else { return false }
        return Self.newsroomWords.contains { $0.hasPrefix(last) }
    }

    /// The kind with this id, if it is offered.
    public func kind(id: String) -> SiteKind? { kinds.first { $0.id == id } }

    /// Shows `category` and chooses its first card, so there is always an answer.
    public func select(_ category: Category) {
        query = ""
        self.category = category
        if let first = choices.first, first != .newsroom || choice != .newsroom { take(first) }
    }

    /// Puts the owner's words from Siri or Shortcuts into the search field. An empty text changes nothing,
    /// and neither do words that come after the first step.
    public func search(for purpose: String) {
        let purpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        guard step == .chooser, !purpose.isEmpty else { return }
        query = purpose
    }

    /// Whether the search is the newsroom's own name, or the start of it.
    private var isNewsroomName: Bool {
        let words = PlainWords.words(in: query)
        return words.count == 1 && words[0].count >= 4 && ["newsroom", "emdash"].contains { $0.hasPrefix(words[0]) }
    }

    /// Whether the model has something to read: enough words, and not the name of a kind, of a
    /// ready-made design or of the newsroom, which the model doesn't know.
    private var wantsKinds: Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kindFinder != nil, text.count >= 3, !isNewsroomName, kindCatalog?.isName(typing: text) != true
        else { return false }
        return !starters.contains { starter in
            Self.designs(of: starter.id, in: catalog).contains { $0.name.localizedCaseInsensitiveCompare(text) == .orderedSame }
        }
    }

    /// Reads the owner's words with the on-device model, such as "I tune pianos", and chooses the best
    /// answer. The word search has already answered. Call it when the owner stops typing.
    ///
    /// - Returns: The kind that is chosen now, or `nil` when the choice stays as it is. An answer that
    ///   comes after more typing or after a press on a card is dropped.
    @discardableResult
    public func findKinds() async -> SiteKind? {
        guard let kindFinder, wantsKinds, foundKinds.isEmpty, !isSettled else { return nil }
        let asked = wordsGeneration
        let found = await kindFinder.kinds(for: query)
        guard !Task.isCancelled, wordsGeneration == asked else { return nil }
        isReadingWords = false
        foundKinds = found.map(\.id)
        guard let first = found.first, choice != .kind(first.id) else { return nil }
        take(.kind(first.id))
        return first
    }

    private func dropKinds(settled: Bool) {
        wordsGeneration += 1
        isReadingWords = false
        isSettled = settled
    }

    /// Records what the owner pressed. One that isn't offered changes nothing. The newsroom ends the
    /// search, so that the owner reads what it is before they go on.
    public func choose(_ choice: Choice) {
        if choice == .newsroom { return select(.newsroom) }
        dropKinds(settled: true)
        take(choice)
    }

    private func take(_ choice: Choice) {
        // Set here and nowhere else, so the kind always agrees with the card that the owner sees.
        defer { draft.siteKind = self.choice == .newsroom ? .emdash : .anglesite }
        switch choice {
        case .blank:
            category = .blank
            draft.starter = nil
        case .kind(let id):
            guard let kind = kind(id: id) else { return }
            category = .starter(kind.starter)
            draft.starter = kind
        case .newsroom:
            category = .newsroom
            draft.starter = nil
        case .design(let id):
            guard let starter = starters.first(where: { Self.designs(of: $0.id, in: catalog).contains { $0.id == id } })
            else { return }
            category = .starter(starter.id)
            draft.starter = nil
            chooseTheme(id: id)
            self.choice = choice
            return
        }
        self.choice = choice
        dropDesign()
    }

    private static func designs(of starter: String, in catalog: ThemeCatalog) -> [Theme] {
        (designs[starter] ?? []).compactMap { id in catalog.offered.first { $0.id == id } }
    }

    // MARK: - Themes

    /// The themes that go with the choice. A theme with a `category` is a ready-made design with
    /// pages of its own, so only a newsroom, which has no starter pages, can have it here.
    public var themes: [Theme] {
        choice == .newsroom ? catalog.offered : Self.looks(in: catalog)
    }

    /// Whether the site gets its theme in a step of its own.
    public var asksForTheme: Bool {
        if case .design = choice { return false }
        return true
    }

    /// Goes on to the themes.
    public func showThemes() {
        guard step == .chooser, asksForTheme, canCreate else { return }
        step = .theme
    }

    /// Goes back to the starters.
    public func back() {
        guard step == .theme else { return }
        step = .chooser
        // A search with no result chose no theme.
        if draft.themeID.isEmpty { chooseDefaultTheme() }
    }

    /// Records the theme and the colors that a description gave to it; an empty id for none. A
    /// ready-made design also says what sort of site it is for.
    public func chooseTheme(id: String, colors: ThemeColors = ThemeColors()) {
        draft.themeID = id
        draft.themeColors = colors
        draft.siteType = catalog.theme(id: id)?.category.flatMap(SiteType.init(rawValue:)) ?? .blank
    }

    /// Goes back to the default theme when the draft still has a ready-made design.
    private func dropDesign() {
        if catalog.theme(id: draft.themeID)?.category != nil { chooseDefaultTheme() }
    }

    /// The search over the themes starts again, because it can hide the default theme.
    private func chooseDefaultTheme() {
        themeSearch.reset()
        chooseTheme(id: Self.defaultThemeID(in: catalog))
    }

    /// The themes that change only how a site looks.
    private static func looks(in catalog: ThemeCatalog) -> [Theme] { catalog.offered.filter { $0.category == nil } }

    private static func defaultThemeID(in catalog: ThemeCatalog) -> String {
        let looks = looks(in: catalog)
        let preferred = catalog.defaultThemeID(for: .blank)
        return looks.first { $0.id == preferred }?.id ?? looks.first?.id ?? catalog.themes.first?.id ?? ""
    }

    // MARK: - Building

    /// The technical detail of each non-fatal build warning (#229) — for Show Details and logs
    /// only, never a row's text: the wizard words each warning from its `ScaffoldProblem` (#2292).
    public var warningDetails: [String] {
        progress.compactMap { if case .warning(_, _, let detail) = $0 { return detail } else { return nil } }
    }

    /// Convenience over ``warningDetails`` for the chooser's "finished with warnings" branch.
    public var hasWarnings: Bool { !warningDetails.isEmpty }

    /// Site registered with no warnings — only then may the chooser open it immediately (else it stays put so warnings are read) (#229).
    public var didCompleteCleanly: Bool { completedSiteID != nil && !hasWarnings }

    /// Runs the scaffolder, accumulating progress. Returns the new site id on success.
    public func build(using scaffolder: SiteScaffolder) async -> String? {
        draft.emdashInstall = emdashInstallToConnect
        step = .building
        for await s in scaffolder.scaffold(draft) {
            progress.append(s)
            if case .failed = s { fatal = s }
            if case .done(let id) = s { completedSiteID = id }
        }
        return completedSiteID
    }
}
