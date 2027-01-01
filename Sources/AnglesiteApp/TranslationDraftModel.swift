import AnglesiteCore
import Foundation
import Observation

/// The sheet in which the owner gets a draft translation of a page, checks it, and adds it to the site
/// (#2947).
///
/// The draft is in the site's settings folder until **Add**, so no publish can have it. `TranslationsModel`
/// owns one and gives it the site.
@MainActor
@Observable
final class TranslationDraftModel {
    typealias Page = PageTranslationsEditor.Page

    enum Step: Equatable {
        /// Choosing the language.
        case setup
        case translating
        case checking
        case adding
    }

    /// The page that gets a translation.
    struct Subject: Identifiable, Equatable {
        let page: Page
        let title: String
        let language: String
        var id: String { page.file }
    }

    /// One text of the page.
    struct Row: Identifiable, Equatable {
        let id: Int
        let passage: PageText.Passage
        let isInParts: Bool
        /// Whether the translator gave nothing for it, so that it began with the original words.
        let isUntranslated: Bool
        var translation: String

        enum Note { case incomplete, untranslated, otherNumbers, inParts }

        /// What the owner must correct, or look at.
        var note: Note? {
            if !passage.accepts(translation) { return .incomplete }
            if stillUntranslated { return .untranslated }
            if !passage.hasNumbers(of: translation) { return .otherNumbers }
            return isInParts ? .inParts : nil
        }

        var stillUntranslated: Bool { isUntranslated && translation == passage.text }
    }

    @ObservationIgnored private unowned let translations: TranslationsModel
    /// Where the open site keeps what isn't part of the site itself. Set by the window.
    @ObservationIgnored var configDirectory: () -> URL? = { nil }
    /// Shows a page that was just added. Set by the window.
    @ObservationIgnored var show: @MainActor (Page) -> Void = { _ in }

    init(translations: TranslationsModel) {
        self.translations = translations
    }

    // MARK: - The inspector

    /// The drafts of the page in the inspector that wait for a check.
    private(set) var waiting: [TranslationDraft] = []

    func load(_ page: Page?) {
        waiting = page.flatMap { page in store?.drafts(ofFile: page.file) } ?? []
    }

    private var store: TranslationDraftStore? { configDirectory().map(TranslationDraftStore.init) }

    // MARK: - The sheet

    /// Non-nil while the sheet is open.
    var subject: Subject?
    private(set) var step = Step.setup
    private(set) var failure: OwnerFacingCopy.Failure?
    /// The language of the translation, as a tag. Empty before the owner chose one.
    var language = "" { didSet { if language != oldValue { languageDidChange() } } }
    /// The new page's address. An entry gets one from its collection.
    var path = ""
    var rows: [Row] = []
    /// The owner says that they read all of it.
    var isChecked = false
    /// Whether the page's code has text that the draft can't have.
    private(set) var leavesTextInCode = false
    /// The page's details with text that stays as it is, in words: `tags`, `item reviewed`.
    private(set) var untranslatedDetails: [String] = []
    /// Whether the translation starts as a draft in the site, as a new post does.
    private(set) var startsAsDraft = false
    /// Whether a page of its own can get another address here.
    private(set) var canChangePath = false
    /// Whether an earlier draft lacks texts that the page has now.
    private(set) var isUpdate = false

    @ObservationIgnored private var text = PageText()
    @ObservationIgnored private var known: [TranslationDraft.Text] = []
    @ObservationIgnored private var taken: Set<String> = []
    @ObservationIgnored private var translator: PageTranslator?
    @ObservationIgnored private var saving: Task<Void, Never>?

    /// Opens the sheet for `page`, with a draft that was made before or with none.
    func open(_ page: Page, draft: TranslationDraft? = nil) async {
        guard await translations.saveEdits(), let site = translations.openSite() else { return }
        let source = site.sourceDirectory
        let title = await translations.title(of: page)
        let (text, language, connected, startsAsDraft) = await Task.detached(priority: .userInitiated) {
            let editor = PageTranslationsEditor(sourceDirectory: source), translator = PageTranslator(sourceDirectory: source)
            return (translator.text(of: page), editor.language(of: page), (try? editor.translations(of: page)) ?? [],
                    translator.startsAsDraft(page))
        }.value
        translator = PageTranslator(sourceDirectory: source)
        self.text = text ?? PageText()
        self.startsAsDraft = startsAsDraft
        leavesTextInCode = self.text.leavesTextInCode
        untranslatedDetails = self.text.untranslatedKeys.map { key in
            key.replacing(/(?<small>[a-z])(?<large>[A-Z])/) { "\($0.output.small) \($0.output.large)" }.lowercased()
        }
        canChangePath = !PageTranslator.isEntry(page)
        taken = Set(connected.filter { $0.obstacle != .missing }.compactMap { $0.language?.lowercased() })
        isChecked = false
        failure = nil
        rows = []
        step = .setup
        subject = Subject(page: page, title: title, language: language)
        self.language = draft?.language ?? ""
        if text == nil {
            failure = ContentActionFailure.plain(String(localized: "Anglesite found no text on this page that it can translate."))
        }
    }

    /// The languages to offer: the ones that the translator has, less the page's own and the ones that
    /// the page is in already.
    func languages(from supported: [String]) -> [(tag: String, name: String)] {
        guard let subject else { return [] }
        func primary(_ tag: String) -> Substring { tag.lowercased().prefix { $0 != "-" } }
        return Set(supported).filter { primary($0) != primary(subject.language) && !taken.contains($0.lowercased()) }
            .map { ($0, PageTranslationsEditor.languageName($0, among: supported)) }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    private func languageDidChange() {
        known = []
        isUpdate = false
        guard let subject, !language.isEmpty else { return }
        path = translator?.suggestedPath(for: subject.page, language: language) ?? ""
        if let draft = store?.drafts(ofFile: subject.page.file).first(where: { $0.language == language }) { use(draft) }
    }

    /// Shows `draft`, or asks to complete it when the page has other text now.
    private func use(_ draft: TranslationDraft) {
        known = draft.texts
        if canChangePath { path = draft.path }
        let texts = PageTranslator.known(known, for: text).compactMap { $0 }
        isUpdate = texts.count < text.passages.count
        if !isUpdate, !texts.isEmpty { check(texts) }
    }

    var canTranslate: Bool { step == .setup && !language.isEmpty && !text.passages.isEmpty }

    /// Makes the draft. The view calls it with the translator of the Mac.
    func translate(with translate: PageTranslator.Translate) async {
        guard canTranslate, let asked = subject else { return }
        step = .translating
        failure = nil
        do {
            let texts = try await PageTranslator.draft(of: text, known: known, with: translate)
            // The owner can close the sheet, and open it for another page, before the answer.
            guard step == .translating, subject == asked else { return }
            check(texts)
            await keep()
        } catch {
            guard step == .translating, subject == asked else { return }
            step = .setup
            // Closing the system's question about a download is no failure.
            guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
            failure = OwnerFacingCopy.Failure(
                summary: String(localized: "Your Mac couldn't translate this page. Your site is unchanged."),
                detail: OwnerPhrasing.technicalDetail(for: error))
        }
    }

    private func check(_ texts: [TranslationDraft.Text]) {
        rows = zip(text.passages, texts).enumerated().map { index, pair in
            Row(id: index, passage: pair.0, isInParts: pair.1.isInParts, isUntranslated: pair.1.isUntranslated,
                translation: pair.1.translation)
        }
        step = .checking
    }

    private var draft: TranslationDraft? {
        guard let subject, !rows.isEmpty else { return nil }
        return TranslationDraft(
            file: subject.page.file, language: language, path: path,
            texts: rows.map {
                .init(source: $0.passage.text, translation: $0.translation, isInParts: $0.isInParts, isUntranslated: $0.stillUntranslated)
            })
    }

    // MARK: - Keeping the draft

    /// Saves the draft a moment after the owner stops typing.
    func textDidChange() {
        guard step == .checking else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { await self?.keep() }
        }
    }

    private func keep() async {
        guard step == .checking, let draft else { return }
        await keep(draft)
    }

    private func keep(_ draft: TranslationDraft) async {
        guard let store else { return }
        do {
            try await Task.detached(priority: .userInitiated) { try store.save(draft) }.value
        } catch {
            failure = OwnerFacingCopy.Failure(
                summary: String(localized: "Anglesite couldn't keep this draft."), detail: OwnerPhrasing.technicalDetail(for: error))
        }
    }

    /// Closes the sheet. The draft stays, and the inspector shows it.
    func close() async {
        saving?.cancel()
        await keep()
        finish()
    }

    /// Closes the sheet and takes the draft away.
    func discard() async {
        saving?.cancel()
        if let id = draft?.id, let store { try? await Task.detached { try store.remove(id) }.value }
        finish()
    }

    private func finish() {
        load(translations.page)
        subject = nil
        rows = []
        language = ""
        step = .setup
    }

    // MARK: - Adding the page

    /// Whether every text is complete. A text with other numbers can be right, so it doesn't count.
    var isComplete: Bool { !rows.isEmpty && rows.allSatisfy { $0.note != .incomplete } }
    var canAdd: Bool { step == .checking && isChecked && isComplete && !path.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Puts the translation that the owner checked in the site, connects the two pages and closes the
    /// sheet. Or says why it can't.
    func add() async {
        guard canAdd, let subject, let translator else { return }
        saving?.cancel()
        if canChangePath { path = ContentScaffold.servedRoute(ContentScaffold.normalizeRoute(path)) }
        guard let draft, path != "/" else { return failure = Self.addressTaken }
        // Before the first wait, so that a second click adds nothing.
        step = .adding
        failure = nil
        await keep(draft)
        let source = translations.openSite()?.sourceDirectory
        let (result, layout) = await Task.detached(priority: .userInitiated) {
            (Result { try translator.changes(adding: draft, of: subject.page, in: subject.language) },
             source.map { PageTranslationsEditor(sourceDirectory: $0).layout() })
        }.value
        switch result {
        case .success(let added):
            let older: PageTranslationsEditor.Change? = if case .older(let change)? = layout { change } else { nil }
            failure = await translations.save(added.changes, older, true)
            guard failure == nil else { break }
            if let store { try? await Task.detached { try store.remove(draft.id) }.value }
            finish()
            return show(added.page)
        case .failure(PageTranslator.Failure.addressTaken):
            failure = Self.addressTaken
        case .failure(PageTranslator.Failure.pageChanged):
            failure = ContentActionFailure.plain(String(
                localized: "The page changed after this draft was made. Close the draft and open it again to translate the new text."))
        case .failure(PageTranslationsEditor.ConnectError.sameLanguage):
            let name = PageTranslationsEditor.languageName(language)
            failure = ContentActionFailure.plain(String(localized: "This page is connected to a page in \(name) already."))
        case .failure(let error):
            failure = ContentActionFailure.failure(.translate, reason: OwnerPhrasing.technicalDetail(for: error), kind: .other)
        }
        step = .checking
    }

    private static var addressTaken: OwnerFacingCopy.Failure {
        ContentActionFailure.plain(String(localized: "Your site has a page at this address already. Choose another one."))
    }
}
