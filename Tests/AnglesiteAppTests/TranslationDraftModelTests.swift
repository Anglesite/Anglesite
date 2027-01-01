import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// The sheet that makes a draft translation and has the owner check it (#2947), on a site in a temporary
/// folder and with a stand-in for the translator of the Mac.
@MainActor
@Suite("Draft a translation of a page", .timeLimit(.minutes(1)))
struct TranslationDraftModelTests {
    typealias Page = PageTranslationsEditor.Page

    private let about = Page(path: "/about/", file: "src/pages/about.astro")
    private let hello = Page(path: "/blog/hello/", file: "src/content/blog/hello.md")

    @MainActor
    private final class Window {
        /// Owns `model`.
        let translations: TranslationsModel
        let root: URL
        var failure: OwnerFacingCopy.Failure?
        private(set) var shown: [String] = []
        private(set) var translated: [String] = []
        var model: TranslationDraftModel { translations.drafts }
        var source: URL { root.appendingPathComponent("Source") }

        init(root: URL, graph: SiteContentGraph) {
            self.root = root
            translations = TranslationsModel(contentGraph: graph)
            translations.openSite = { ("site-a", root.appendingPathComponent("Source"), true) }
            translations.save = { [weak self] changes, _, _ in
                if let failure = self?.failure { return failure }
                try? PageTranslationsEditor.write(changes, under: root.appendingPathComponent("Source"))
                return nil
            }
            model.configDirectory = { root.appendingPathComponent("Config") }
            model.show = { [weak self] page in self?.shown.append(page.file) }
        }

        func translate(_ error: (any Error)? = nil) async {
            await model.translate { [self] texts in
                if let error { throw error }
                translated += texts.map { String($0.characters) }
                return texts.map { AttributedString("es ") + $0 }
            }
        }

        /// Opens the sheet and makes a draft in Spanish.
        func draft(_ page: Page) async {
            await model.open(page)
            model.language = "es"
            await translate()
        }

        func files() throws -> Set<String> { Set(try FileManager.default.subpathsOfDirectory(atPath: source.path)) }
        func text(_ path: String) -> String? { try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8) }
        func write(_ path: String, _ text: String) throws {
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func withWindow(_ body: (Window) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let graph = SiteContentGraph()
        await graph.upsertPage(.init(
            id: "site-a:page:/about", siteID: "site-a", route: "/about", filePath: about.file, title: "About", lastModified: Date()))
        let window = Window(root: root, graph: graph)
        try window.write(".site-config", "LANG=en\n")
        try window.write(about.file, "<BaseLayout title=\"About\"><p>Open until 5</p><p>See <a href=\"/x/\">this</a></p></BaseLayout>\n")
        try window.write(hello.file, "---\ntitle: Hello\n---\n\nHello\n")
        try await body(window)
    }

    @Test("a draft waits outside the site until the owner says that they checked it")
    func checks() async throws {
        try await withWindow { window in
            let model = window.model
            let before = try window.files()
            await window.draft(about)
            #expect(model.subject?.title == "About")
            #expect(model.step == .checking)
            #expect(model.rows.map(\.translation) == ["es About", "es Open until 5", "es See ⟦1 this⟧"])
            #expect(model.path == "/es/about/")
            #expect(try window.files() == before)

            #expect(!model.canAdd)
            await model.add()
            #expect(try window.files() == before)

            model.isChecked = true
            #expect(model.canAdd)
            model.rows[2].translation = "Sin el enlace"
            #expect(model.rows[2].note == .incomplete)
            #expect(!model.canAdd)
            await model.add()
            #expect(try window.files() == before)

            model.rows[2].translation = "Mira ⟦1 esto⟧"
            model.rows[1].translation = "Abierto hasta las 6"
            #expect(model.rows.map(\.note) == [nil, .otherNumbers, nil])
            model.path = "es/Acerca de"
            await model.add()
            #expect(model.subject == nil)
            #expect(window.shown == ["src/pages/es/acerca-de.astro"])
            #expect(window.text("src/pages/es/acerca-de.astro")
                == "<BaseLayout title=\"es About\"><p>Abierto hasta las 6</p><p>Mira <a href=\"/x/\">esto</a></p></BaseLayout>\n")
            #expect(try PageTranslationsEditor(sourceDirectory: window.source).translations(of: about).map(\.path) == ["/es/acerca-de/"])
            model.load(about)
            #expect(model.waiting == [])
        }
    }

    @Test("a draft that is checked later keeps the corrections, and only new text is translated")
    func later() async throws {
        try await withWindow { window in
            let model = window.model
            await window.draft(about)
            model.rows[0].translation = "Sobre nosotros"
            await model.close()
            await window.translations.load(about)
            #expect(model.waiting.map(\.language) == ["es"])

            await model.open(about, draft: model.waiting.first)
            #expect(model.step == .checking)
            #expect(model.rows[0].translation == "Sobre nosotros")
            #expect(!model.isChecked)
            await model.close()

            try window.write(about.file, "<BaseLayout title=\"About\"><p>New words</p></BaseLayout>\n")
            await model.open(about, draft: model.waiting.first)
            #expect(model.step == .setup)
            #expect(model.isUpdate)
            await window.translate()
            #expect(window.translated.suffix(1) == ["New words"])
            #expect(model.rows.map(\.translation) == ["Sobre nosotros", "es New words"])

            await model.discard()
            #expect(model.subject == nil)
            #expect(model.waiting == [])
            await model.open(about)
            model.language = "es"
            #expect(model.step == .setup)
        }
    }

    @Test("a page that changed while its draft was open isn't added")
    func changedMeanwhile() async throws {
        try await withWindow { window in
            await window.draft(about)
            window.model.isChecked = true
            try window.write(about.file, "<p>Other words</p>")
            await window.model.add()
            #expect(window.model.failure != nil)
            #expect(window.model.step == .checking)
            #expect(window.text("src/pages/es/about.astro") == nil)
        }
    }

    @Test("an address that is taken, and a save that failed, leave the draft open")
    func failures() async throws {
        try await withWindow { window in
            let model = window.model
            await window.draft(about)
            model.isChecked = true
            for path in ["/about", "//", "日本"] {
                model.path = path
                await model.add()
                #expect(model.failure != nil, "\(path)")
                #expect(model.step == .checking)
            }
            window.failure = .init(summary: "No", detail: nil)
            model.path = "/es/about"
            await model.add()
            #expect(model.failure?.summary == "No")
            #expect(model.subject != nil)
            model.load(about)
            #expect(model.waiting.count == 1)
            #expect(window.shown == [])
        }
    }

    @Test("a translator that fails leaves nothing, and a closed question about a download is no failure")
    func translatorFails() async throws {
        try await withWindow { window in
            let model = window.model
            await model.open(about)
            model.language = "es"
            await window.translate(CocoaError(.userCancelled))
            #expect(model.step == .setup)
            #expect(model.failure == nil)
            await window.translate(CocoaError(.featureUnsupported))
            #expect(model.failure != nil)
            #expect(model.canTranslate)
            model.load(about)
            #expect(model.waiting == [])
        }
    }

    @Test("offers the translator's languages, less the page's own and the ones that it has")
    func languages() async throws {
        try await withWindow { window in
            let editor = PageTranslationsEditor(sourceDirectory: window.source)
            try window.write("src/pages/de.astro", "x")
            try PageTranslationsEditor.write(
                editor.connect(about, language: "en", to: Page(path: "/de/", file: "src/pages/de.astro"), language: "de"), under: window.source)
            await window.model.open(about)
            let offered = window.model.languages(from: ["en", "en-GB", "de", "pt", "pt-PT", "es"])
            #expect(Set(offered.map(\.tag)) == ["pt", "pt-PT", "es"])
            #expect(offered.allSatisfy { !$0.name.isEmpty })
        }
    }

    @Test("a post has no address to choose, and a page with no text has no draft")
    func postsAndEmptyPages() async throws {
        try await withWindow { window in
            let model = window.model
            await window.draft(hello)
            #expect(!model.canChangePath)
            #expect(model.path == "/blog/hello-es/")
            model.isChecked = true
            await model.add()
            #expect(window.text("src/content/blog/hello-es.md")?.contains("lang: \"es\"") == true)

            try window.write(about.file, "<BaseLayout />")
            await model.open(about)
            model.language = "es"
            #expect(model.failure != nil)
            #expect(!model.canTranslate)
        }
    }

    @Test("An answer that comes after the sheet has another page is left out")
    func lateAnswer() async throws {
        try await withWindow { window in
            await window.model.open(about)
            window.model.language = "es"
            await window.model.translate { texts in
                await window.model.close()
                await window.model.open(hello)
                return texts
            }
            #expect(window.model.step == .setup)
            #expect(window.model.rows.isEmpty)
            #expect(window.model.subject?.page == hello)
        }
    }

    @Test("Two corrections of the same words stay apart when the draft is opened again")
    func repeatedWords() async throws {
        try await withWindow { window in
            let model = window.model
            try window.write(about.file, "<p>Open</p><p>Open</p>\n")
            await window.draft(about)
            model.rows[0].translation = "Abierto"
            model.rows[1].translation = "Abrir"
            await model.close()
            await window.translations.load(about)
            await model.open(about, draft: model.waiting.first)
            #expect(model.rows.map(\.translation) == ["Abierto", "Abrir"])
        }
    }

    @Test("A text that the translator left empty says so until the owner changes it")
    func untranslated() async throws {
        try await withWindow { window in
            let model = window.model
            await model.open(hello)
            model.language = "es"
            await model.translate { $0.map { _ in AttributedString("") } }
            #expect(model.rows.map(\.note) == [.untranslated, .untranslated])
            await model.close()
            await window.translations.load(hello)
            await model.open(hello, draft: model.waiting.first)
            #expect(model.rows.map(\.note) == [.untranslated, .untranslated])
            model.rows[0].translation = "Hola"
            #expect(model.rows.map(\.note) == [nil, .untranslated])
        }
    }

    @Test("A page that changed is said only for that page, and its details that stay are named")
    func notices() async throws {
        try await withWindow { window in
            let model = window.model
            await window.draft(about)
            await model.close()
            try window.write(about.file, "<p>New words</p>\n")
            await window.translations.load(about)
            await model.open(about, draft: model.waiting.first)
            #expect(model.isUpdate)
            model.language = ""
            #expect(!model.isUpdate)
            model.language = "es"
            #expect(model.isUpdate)
            await model.close()
            try window.write(hello.file, "---\ntitle: Hello\nitemReviewed: A book\ntags: [a]\n---\n\nHello\n")
            await model.open(hello)
            #expect(!model.isUpdate)
            #expect(model.untranslatedDetails == ["item reviewed", "tags"])
        }
    }

    @Test("A second click on Add adds nothing")
    func addTwice() async throws {
        try await withWindow { window in
            let model = window.model
            await window.draft(about)
            model.isChecked = true
            async let first: Void = model.add()
            async let second: Void = model.add()
            _ = await (first, second)
            #expect(window.shown == ["src/pages/es/about.astro"])
            #expect(model.subject == nil)
            #expect(model.failure == nil)
        }
    }
}
