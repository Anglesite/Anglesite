import AnglesiteCore
import Foundation
import Observation

/// The translations of the page in the inspector, and the sheet that connects another one (#2947).
///
/// `SiteWindowModel` owns one for as long as its window is open. `PageTranslationsEditor` reads the
/// site and works out each change; `save` writes it, so that the site's history and ⌘Z get it as one
/// step.
@MainActor
@Observable
final class TranslationsModel {
    typealias Page = PageTranslationsEditor.Page

    /// A page or post that can be a translation.
    struct Candidate: Identifiable, Hashable {
        let page: Page
        let title: String
        var isDraft = false
        var id: String { page.file }
    }

    /// One row of the inspector: another language of the page.
    struct Row: Identifiable, Equatable {
        let path: String
        /// `nil` when the row is named by its address already.
        let title: String?
        /// The language, or the address of a deleted page whose language went with it.
        let name: String
        let obstacle: PageTranslationsEditor.Obstacle?
        var id: String { path }
    }

    /// The site that the window shows now, and whether the app edits its posts. Set by the window, as
    /// are the two below.
    @ObservationIgnored var openSite: () -> (id: String, sourceDirectory: URL, hasPosts: Bool)? = { nil }
    /// Saves what the owner has typed in the window. `false` when some of it can't be saved, because a
    /// change to a file that has unsaved edits would lose one of the two.
    @ObservationIgnored var saveEdits: @MainActor () async -> Bool = { true }
    /// Writes changes to the site as one step, with the layout's change outside Undo. `nil` when it could.
    @ObservationIgnored var save: @MainActor (
        _ changes: [PageTranslationsEditor.Change], _ layout: PageTranslationsEditor.Change?, _ connects: Bool
    ) async -> OwnerFacingCopy.Failure? = { _, _, _ in nil }

    private let contentGraph: SiteContentGraph
    /// The sheet that makes and checks a draft translation.
    @ObservationIgnored private(set) lazy var drafts = TranslationDraftModel(translations: self)

    init(contentGraph: SiteContentGraph) {
        self.contentGraph = contentGraph
    }

    // MARK: - The inspector

    /// The page that `rows` is about, or `nil` before the first one is read.
    private(set) var page: Page?
    private(set) var rows: [Row] = []
    /// Why `rows` couldn't be read, or why a page couldn't be disconnected.
    private(set) var failure: OwnerFacingCopy.Failure?
    /// Whether the site's layout is the owner's own, so that its pages don't show the links.
    private(set) var layoutShowsNoLinks = false
    /// Changes when the site's files do, so that the inspector reads the page again.
    private(set) var revision = 0

    /// The site's files changed: a page was added, renamed or deleted, or a change was undone.
    func siteContentDidChange() { revision += 1 }

    /// The page behind the file in the inspector, or `nil` when the file isn't in the open site.
    func page(file: URL, route: String) -> Page? {
        guard let root = openSite()?.sourceDirectory.standardizedFileURL.pathComponents else { return nil }
        let path = file.standardizedFileURL.pathComponents
        guard path.count > root.count, path.starts(with: root) else { return nil }
        return Page(path: route, file: path.dropFirst(root.count).joined(separator: "/"))
    }

    /// Reads the translations of `page` for the inspector.
    func load(_ page: Page?) async {
        guard let page, let site = openSite() else {
            drafts.load(nil)
            self.page = nil
            rows = []
            failure = nil
            return
        }
        let editor = PageTranslationsEditor(sourceDirectory: site.sourceDirectory)
        let candidates = await candidates(in: site)
        let (read, layout, own) = await Task.detached(priority: .userInitiated) {
            (Result { try editor.translations(of: page) }, editor.layout(), editor.language(of: page))
        }.value
        guard !Task.isCancelled else { return }
        self.page = page
        drafts.load(page)
        layoutShowsNoLinks = layout == .ownersOwn
        switch read {
        case .success(let translations):
            failure = nil
            let tags = translations.compactMap(\.language) + [own]
            rows = translations.map { translation in
                guard let language = translation.language else {
                    return Row(path: translation.path, title: nil, name: translation.path, obstacle: translation.obstacle)
                }
                return Row(
                    path: translation.path,
                    title: candidates.first { $0.page.file == translation.file || $0.page.path == translation.path }?.title
                        ?? translation.path,
                    name: PageTranslationsEditor.languageName(language, among: tags),
                    obstacle: translation.obstacle)
            }
        case .failure(let error):
            rows = []
            failure = Self.unreadable(error)
        }
    }

    /// Takes the page of `row` out of the translations of the page in the inspector.
    func disconnect(_ row: Row) async {
        guard let page, let site = openSite() else { return }
        let editor = PageTranslationsEditor(sourceDirectory: site.sourceDirectory)
        let changes = await Task.detached(priority: .userInitiated) {
            Result { try editor.disconnect(path: row.path, from: page) }
        }.value
        switch changes {
        case .success(let changes): failure = await save(changes, nil, false)
        case .failure(let error): failure = Self.unreadable(error)
        }
    }

    private static func unreadable(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't read which pages are translations of each other."),
                safe: String(localized: "Your pages are unchanged.")),
            detail: OwnerPhrasing.technicalDetail(for: error))
    }

    // MARK: - The sheet

    /// Non-nil while the Add Translation sheet is open: the page that gets a translation.
    var adding: Candidate?
    var searchText = ""
    /// The pages that can be chosen, by title.
    private(set) var candidates: [Candidate] = []
    /// The chosen translation. Its language is read, or guessed from its address.
    var selection: Candidate.ID? {
        didSet {
            guard selection != oldValue, let selected, let editor else { return }
            let known = editor.language(of: selected.page)
            isTranslationLanguageFixed = editor.isLanguageFixed(of: selected.page)
            let guess = Self.sameTag(known, effective(pageLanguage)) && !isTranslationLanguageFixed
                ? Self.language(inPath: selected.page.path) : nil
            translationLanguage = pickerTag(guess ?? known)
            sheetFailure = nil
        }
    }
    /// Language tags as `LanguagePicker` has them: empty is the site's own language.
    var pageLanguage = "" { didSet { if pageLanguage != oldValue { sheetFailure = nil } } }
    var translationLanguage = "" { didSet { if translationLanguage != oldValue { sheetFailure = nil } } }
    private(set) var siteLanguage = "en"
    /// Whether a page's own code states its language, so that it can't be changed here.
    private(set) var isPageLanguageFixed = false
    private(set) var isTranslationLanguageFixed = false
    private(set) var isConnecting = false
    /// Why the last Connect did nothing.
    private(set) var sheetFailure: OwnerFacingCopy.Failure?
    @ObservationIgnored private var editor: PageTranslationsEditor?
    /// Every page's title by its file, for a message about a page that is connected already.
    @ObservationIgnored private var titles: [String: String] = [:]

    var selected: Candidate? { candidates.first { $0.id == selection } }

    /// The candidates that the search finds.
    var foundCandidates: [Candidate] {
        let words = searchText.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return candidates }
        return candidates.filter {
            $0.title.localizedStandardContains(words) || $0.page.path.localizedStandardContains(words)
        }
    }

    /// What the owner must change before the two pages can be connected.
    var problem: String? {
        guard selected != nil, Self.sameTag(effective(pageLanguage), effective(translationLanguage)) else { return nil }
        let name = PageTranslationsEditor.languageName(effective(pageLanguage))
        return String(localized: "Both pages are in \(name). Set the language of the translation.")
    }

    var canConnect: Bool {
        selected != nil && problem == nil && !isConnecting
            && [pageLanguage, translationLanguage].allSatisfy { $0.isEmpty || Self.isLanguageTag($0) }
    }

    /// Opens the sheet for `page`, after the window saved its edits.
    func openSheet(for page: Page) async {
        guard await saveEdits(), let site = openSite() else { return }
        let editor = PageTranslationsEditor(sourceDirectory: site.sourceDirectory)
        let all = await candidates(in: site)
        let (connected, language, siteLanguage, isFixed) = await Task.detached(priority: .userInitiated) {
            ((try? editor.translations(of: page)) ?? [], editor.language(of: page), editor.siteLanguage,
             editor.isLanguageFixed(of: page))
        }.value
        let taken = Set(connected.filter { $0.obstacle != .missing }.map(\.path)).union([page.path])

        self.editor = editor
        self.siteLanguage = siteLanguage
        titles = Dictionary(all.map { ($0.page.file, $0.title) }, uniquingKeysWith: { first, _ in first })
        candidates = all.filter { !taken.contains($0.page.path) && $0.page.file != page.file }
        searchText = ""
        selection = nil
        pageLanguage = pickerTag(language)
        translationLanguage = ""
        isPageLanguageFixed = isFixed
        isTranslationLanguageFixed = false
        sheetFailure = nil
        adding = all.first { $0.page.file == page.file } ?? Candidate(page: page, title: page.path)
    }

    /// Connects the chosen page and closes the sheet, or says why it can't.
    func connect() async {
        guard canConnect, let editor, let page = adding?.page, let translation = selected?.page else { return }
        isConnecting = true
        defer { isConnecting = false }
        let (pageLanguage, translationLanguage) = (effective(pageLanguage), effective(translationLanguage))
        let (result, layout) = await Task.detached(priority: .userInitiated) {
            (Result {
                try editor.connect(page, language: pageLanguage, to: translation, language: translationLanguage)
            }, editor.layout())
        }.value
        switch result {
        case .success(let changes):
            let older: PageTranslationsEditor.Change? = if case .older(let change) = layout { change } else { nil }
            sheetFailure = await save(changes, older, true)
            if sheetFailure == nil { adding = nil }
        case .failure(PageTranslationsEditor.ConnectError.sameLanguage(let tag, let file)):
            let name = PageTranslationsEditor.languageName(tag, among: [pageLanguage, translationLanguage])
            sheetFailure = ContentActionFailure.plain(String(
                localized: "“\(title(ofFile: file))” is already the page in \(name). Disconnect it first, or choose another language."))
        case .failure(PageTranslationsEditor.ConnectError.statesOtherLanguage(let file)):
            sheetFailure = ContentActionFailure.plain(String(
                localized: "“\(title(ofFile: file))” sets its own language, so Anglesite can't change it here."))
        case .failure(let error):
            sheetFailure = Self.unreadable(error)
        }
    }

    // MARK: - Pages and languages

    /// The site's pages and posts that have an address of their own, by title.
    private func candidates(in site: (id: String, sourceDirectory: URL, hasPosts: Bool)) async -> [Candidate] {
        let pages = await contentGraph.pages(for: site.id).compactMap { page -> Candidate? in
            // The page for a wrong address has no translation, and a pattern is not one page.
            guard page.route != "/404", page.route != "/404/", !page.route.contains("[") else { return nil }
            return Candidate(page: Page(path: page.route, file: page.filePath), title: page.title ?? page.route)
        }
        let posts = site.hasPosts ? await contentGraph.posts(for: site.id).compactMap { post -> Candidate? in
            guard let address = postAddress(for: post) else { return nil }
            return Candidate(page: Page(path: address, file: post.filePath), title: post.title, isDraft: post.draft)
        } : []
        return (pages + posts).sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.page.path < $1.page.path : order == .orderedAscending
        }
    }

    /// The title of `page`, or its address when it has none.
    func title(of page: Page) async -> String {
        guard let site = openSite() else { return page.path }
        return await candidates(in: site).first { $0.page.file == page.file }?.title ?? page.path
    }

    private func title(ofFile file: String?) -> String {
        file.flatMap { titles[$0] } ?? String(localized: "Another page")
    }

    private func effective(_ tag: String) -> String { tag.isEmpty ? siteLanguage : tag }
    private func pickerTag(_ tag: String) -> String { Self.sameTag(tag, siteLanguage) ? "" : tag }

    private static func sameTag(_ one: String, _ other: String) -> Bool { one.lowercased() == other.lowercased() }

    static func isLanguageTag(_ tag: String) -> Bool {
        tag.wholeMatch(of: /[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*/) != nil
    }

    /// The language that an address such as `/es/acerca-de/` starts with.
    static func language(inPath path: String) -> String? {
        guard let folder = path.split(separator: "/").first.map(String.init),
              let match = folder.wholeMatch(of: /([a-z]{2})(-[A-Za-z]{2})?/),
              Locale.LanguageCode(String(match.1)).isISOLanguage else { return nil }
        return folder
    }
}
