import AnglesiteSiteModel
import Foundation
import Observation

/// Observable state behind the New Site template chooser (#1071): theme selection, Untitled
/// naming, and scaffold progress. All rules (when Create is enabled, what the site is named,
/// when the finished site may open) live here rather than in the views, so they can be
/// unit-tested without SwiftUI.
///
/// The chooser deliberately asks exactly one question — which template — the iWork model.
/// Name ("Untitled"), save location (the sites root), domain (deferred to publish), and
/// homepage content (the template's placeholder copy) are all defaulted, not asked.
@MainActor
@Observable
public final class NewSiteWizardModel {
    /// The chooser's two states; ``NewSiteWizardModel/build(using:)`` is the only transition.
    public enum Step: Int, CaseIterable {
        /// The template grid — the only step with user input.
        case chooser
        /// Terminal step while ``NewSiteWizardModel/build(using:)`` runs; ``canCreate`` is
        /// always `false` here.
        case building
    }

    /// The step currently shown. Mutated only by ``build(using:)``.
    public private(set) var step: Step = .chooser
    /// The answers handed to the scaffolder at build time. Only ``NewSiteDraft/themeID`` is
    /// user-set (via the grid); everything else keeps the Untitled defaults from init.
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

    /// The full theme set the grid filters from via ``filteredThemes``; not shown directly.
    public let catalog: ThemeCatalog

    /// The six chooser sidebar categories, in the order the sidebar lists them (design spec
    /// `docs/superpowers/specs/2026-07-31-curated-theme-ports-design.md` §4).
    /// ``SiteType/community`` is excluded — hosted communities are a separate creation flow
    /// (`NewCommunityWizardModel`), not a chooser category.
    public static let chooserCategories: [SiteType] = [.business, .personal, .blog, .portfolio, .organization, .blank]

    /// The site kinds the chooser offers (#2050), in menu order: an Anglesite site (the default)
    /// or an EmDash site, for a team of writers who work in the browser. Owner-facing copy lives
    /// in the app, not here.
    public nonisolated static let siteKindChoices: [AnglesitePackage.SiteKind] = [.anglesite, .emdash]

    /// For an EmDash site: connect an install the owner already has (#2106) rather than set up
    /// a new one. Ignored for an Anglesite site.
    public var connectsExistingEmDash = false {
        // Switching away forgets the last look, so switching back searches afresh.
        didSet { if !connectsExistingEmDash { emdashSearch.reset() } }
    }
    /// The search for those installs, and the owner's pick.
    public let emdashSearch: EmDashInstallSearch

    /// The sidebar category currently selected. Starts on ``SiteType/blank`` — today's
    /// default: all built-in CSS-var themes, no site type recorded.
    public private(set) var selectedCategory: SiteType = .blank

    /// The search field over the themes, which also takes a description of one.
    public let themeSearch: ThemeSearch

    /// The chosen theme with its colors. `nil` when nothing is chosen.
    public var themeChoice: ThemeChoice? {
        get { draft.themeID.isEmpty ? nil : ThemeChoice(id: draft.themeID, colors: draft.themeColors) }
        set {
            draft.themeID = newValue?.id ?? ""
            draft.themeColors = newValue?.colors ?? ThemeColors()
        }
    }

    /// Creates the model with a fully-defaulted Untitled draft.
    ///
    /// - Parameters:
    ///   - catalog: The full theme set; filtered per category for the grid (``filteredThemes``)
    ///     and for seeding the initial ``NewSiteDraft/themeID`` below.
    ///   - isNameTaken: Availability check for a candidate display name (e.g. "Untitled 2").
    ///     The caller decides what "taken" means — the launcher checks both the recents
    ///     registry and the sites root on disk. Non-escaping: consulted only here, at init.
    ///   - emdashSearch: The search behind "Connect One I Already Have" for an EmDash site
    ///     (#2106). Tests inject one with stubbed sources.
    ///   - themeSearch: The search field over the themes. The default one finds names only.
    public init(
        catalog: ThemeCatalog,
        isNameTaken: (String) -> Bool,
        emdashSearch: EmDashInstallSearch = EmDashInstallSearch(),
        themeSearch: ThemeSearch = ThemeSearch()
    ) {
        self.catalog = catalog
        self.themeSearch = themeSearch
        self.emdashSearch = emdashSearch
        let name = Self.untitledName(isTaken: isNameTaken)
        // headline "" on purpose (overriding NewSiteDraft's default of `name`): the scaffolder
        // skips the homepage write for a contentless draft, leaving the template's placeholder
        // copy for the owner to edit in the preview (#1071).
        var draft = NewSiteDraft(siteType: .blank, name: name,
                                 saveFileName: "\(name).anglesite", headline: "")
        // Pre-select from the Blank-filtered set (matching selectedCategory's .blank default),
        // not the raw catalog — otherwise a categorized pack theme ordered ahead of the
        // built-ins could get pre-selected while the (Blank-filtered) grid shows no selection.
        draft.themeID = Self.themes(in: catalog, matching: .blank).first?.id ?? catalog.themes.first?.id ?? ""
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

    /// Gate for the chooser's Create button (and double-click): a real catalog theme is
    /// selected, no build is running, and an EmDash site connecting to an existing install has
    /// one picked that can be connected.
    public var canCreate: Bool {
        guard step == .chooser, catalog.theme(id: draft.themeID) != nil else { return false }
        return emdashInstallToConnect != nil || !connectsToExistingInstall
    }

    /// Whether this build connects an existing EmDash install.
    public var connectsToExistingInstall: Bool { draft.siteKind == .emdash && connectsExistingEmDash }

    /// The install the build will connect, when it connects one.
    public var emdashInstallToConnect: EmDashInstall? {
        connectsToExistingInstall ? emdashSearch.connectableSelection : nil
    }

    /// The offered themes (``ThemeCatalog/offered``) matching ``selectedCategory``: themes whose `category` equals the
    /// selection's raw value, or — for ``SiteType/blank`` — themes with no `category` at all
    /// (the built-in CSS-var themes today; pack schema per spec §1).
    public var filteredThemes: [Theme] { Self.themes(in: catalog, matching: selectedCategory) }

    private static func themes(in catalog: ThemeCatalog, matching category: SiteType) -> [Theme] {
        if category == .blank { return catalog.offered.filter { $0.category == nil } }
        return catalog.offered.filter { $0.category == category.rawValue }
    }

    /// Switches the sidebar to `category`: records it on ``NewSiteDraft/siteType`` and
    /// pre-selects a theme from the filtered set — the category's flagship pack
    /// (``ThemeCatalog/defaultThemeID(for:)``) when present in the filtered set, else the
    /// filtered set's first entry, else no selection (a category with no ported themes yet
    /// shows an empty grid; ``canCreate`` is false until one exists).
    public func selectCategory(_ category: SiteType) {
        selectedCategory = category
        draft.siteType = category
        let candidates = Self.themes(in: catalog, matching: category)
        let preferred = catalog.defaultThemeID(for: category)
        // Another category is another list, so its search starts empty.
        themeSearch.reset()
        themeChoice = (candidates.first { $0.id == preferred } ?? candidates.first).map { ThemeChoice(id: $0.id) }
    }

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
