import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// The inspector's Translations section and the Add Translation sheet (#2947), on a site in a temporary
/// folder. What the changes hold is covered by `PageTranslationsTests`.
@MainActor
@Suite("Add a translation of a page", .timeLimit(.minutes(1)))
struct TranslationsModelTests {
    typealias Page = PageTranslationsEditor.Page

    private let about = Page(path: "/about/", file: "src/pages/about.astro")
    private let acerca = Page(path: "/es/acerca-de/", file: "src/pages/es/acerca-de.astro")
    private let uber = Page(path: "/ueber/", file: "src/pages/ueber.astro")
    private let hola = Page(path: "/blog/hola/", file: "src/content/blog/hola.md")

    /// The model with a stand-in for the window, which writes the changes with no history.
    @MainActor
    private final class Window {
        let model: TranslationsModel
        let source: URL
        var savesEdits = true
        var failure: OwnerFacingCopy.Failure?
        private(set) var saves: [(files: [String], layout: String?, connects: Bool)] = []

        init(source: URL, graph: SiteContentGraph, hasPosts: Bool) {
            self.source = source
            model = TranslationsModel(contentGraph: graph)
            model.openSite = { ("site-a", source, hasPosts) }
            model.saveEdits = { [weak self] in self?.savesEdits ?? false }
            model.save = { [weak self] changes, layout, connects in
                self?.saves.append((changes.map(\.relativePath), layout?.relativePath, connects))
                if let failure = self?.failure { return failure }
                try? PageTranslationsEditor.write(changes + [layout].compactMap { $0 }, under: source)
                return nil
            }
        }

        func connect(_ page: Page, to other: Page) async {
            await model.openSheet(for: page)
            model.selection = other.file
            await model.connect()
        }
    }

    private func withWindow(
        files: [String: String] = [:], hasPosts: Bool = true, _ body: (Window) async throws -> Void
    ) async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("translations-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: source) }
        let all = [
            ".site-config": "LANG=en\n",
            about.file: "<BaseLayout title=\"About\"></BaseLayout>",
            acerca.file: "<BaseLayout title=\"Acerca de\"></BaseLayout>",
            uber.file: "<BaseLayout title=\"Über uns\" lang=\"de\"></BaseLayout>",
            hola.file: "---\ntitle: Hola\ndraft: true\n---\n",
        ].merging(files) { _, new in new }
        for (path, text) in all {
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let graph = SiteContentGraph()
        for (route, file, title) in [
            ("/about", about.file, "About"), ("/es/acerca-de", acerca.file, "Acerca de"), ("/ueber", uber.file, "Über uns"),
            ("/404", "src/pages/404.astro", "Not found"),
        ] {
            await graph.upsertPage(.init(
                id: "site-a:page:\(route)", siteID: "site-a", route: route, filePath: file, title: title, lastModified: Date()))
        }
        await graph.upsertPost(.init(
            id: "site-a:post:hola", siteID: "site-a", collection: "blog", slug: "hola", title: "Hola", draft: true,
            publishDate: nil, tags: [], filePath: hola.file, lastModified: Date()))
        try await body(Window(source: source, graph: graph, hasPosts: hasPosts))
    }

    // MARK: The sheet

    @Test("the sheet has every other page with an address, by title")
    func candidates() async throws {
        try await withWindow { window in
            await window.model.openSheet(for: about)
            #expect(window.model.adding?.title == "About")
            #expect(window.model.candidates.map(\.title) == ["Acerca de", "Hola", "Über uns"])
            #expect(window.model.candidates.map(\.isDraft) == [false, true, false])
            window.model.searchText = " acerca"
            #expect(window.model.foundCandidates.map(\.page) == [acerca])
            window.model.searchText = "/blog/"
            #expect(window.model.foundCandidates.map(\.page) == [hola])
        }
    }

    @Test("a site whose posts are edited in its CMS has only its pages in the sheet")
    func noPosts() async throws {
        try await withWindow(hasPosts: false) { window in
            await window.model.openSheet(for: about)
            #expect(window.model.candidates.map(\.title) == ["Acerca de", "Über uns"])
        }
    }

    @Test("edits that can't be saved keep the sheet closed")
    func unsavedEdits() async throws {
        try await withWindow { window in
            window.savesEdits = false
            await window.model.openSheet(for: about)
            #expect(window.model.adding == nil)
        }
    }

    @Test("a chosen page's language is its own, else the one in its address, else for the owner to set")
    func languages() async throws {
        try await withWindow { window in
            let model = window.model
            await model.openSheet(for: about)
            #expect(model.pageLanguage == "" && !model.isPageLanguageFixed && !model.canConnect)

            model.selection = acerca.file
            #expect(model.translationLanguage == "es" && !model.isTranslationLanguageFixed && model.canConnect)

            model.selection = uber.file
            #expect(model.translationLanguage == "de" && model.isTranslationLanguageFixed && model.canConnect)

            model.selection = hola.file
            #expect(model.translationLanguage == "" && !model.canConnect)
            #expect(model.problem?.hasPrefix("Both pages are in ") == true)
            model.translationLanguage = "not a tag"
            #expect(model.problem == nil && !model.canConnect)
            model.translationLanguage = "es"
            #expect(model.canConnect)
        }
    }

    @Test("an address starts with a language only when its first folder is one", arguments: [
        ("/es/acerca-de/", "es"), ("/pt-br/sobre/", "pt-br"), ("/about/", nil), ("/qq/x/", nil), ("/", nil),
    ])
    func languageInPath(path: String, language: String?) {
        #expect(TranslationsModel.language(inPath: path) == language)
    }

    // MARK: Connecting

    @Test("Connect saves the change, closes the sheet, and both pages show it")
    func connects() async throws {
        try await withWindow { window in
            await window.connect(about, to: acerca)
            #expect(window.model.adding == nil)
            #expect(window.saves.map(\.files) == [[PageTranslations.relativePath]])
            #expect(window.saves.first?.connects == true && window.saves.first?.layout == nil)

            await window.model.load(about)
            #expect(window.model.rows.map(\.title) == ["Acerca de"])
            #expect(window.model.rows.map(\.path) == ["/es/acerca-de/"])
            await window.model.load(acerca)
            #expect(window.model.rows.map(\.title) == ["About"])

            // A connected page isn't offered again.
            await window.model.openSheet(for: about)
            #expect(window.model.candidates.map(\.title) == ["Hola", "Über uns"])
        }
    }

    @Test("a failed save stays in the sheet, with its reason")
    func failedSave() async throws {
        try await withWindow { window in
            window.failure = .init(summary: "No", detail: nil)
            await window.connect(about, to: acerca)
            #expect(window.model.adding != nil && window.model.sheetFailure?.summary == "No")
            window.model.translationLanguage = "it"
            #expect(window.model.sheetFailure == nil)
        }
    }

    @Test("a language that another connected page has is refused by that page's title")
    func takenLanguage() async throws {
        try await withWindow { window in
            await window.connect(about, to: acerca)
            await window.model.openSheet(for: about)
            window.model.selection = hola.file
            window.model.translationLanguage = "es"
            await window.model.connect()
            #expect(window.model.adding != nil)
            #expect(window.model.sheetFailure?.summary.contains("“Acerca de”") == true)
            #expect(window.saves.count == 1)
        }
    }

    // MARK: The inspector

    @Test("a row says why visitors don't see the page, and can be disconnected")
    func disconnects() async throws {
        try await withWindow { window in
            await window.model.openSheet(for: about)
            window.model.selection = hola.file
            window.model.translationLanguage = "es"
            await window.model.connect()
            await window.model.load(about)
            #expect(window.model.rows.map(\.obstacle) == [.draft])

            let row = try #require(window.model.rows.first)
            await window.model.disconnect(row)
            #expect(window.saves.last?.connects == false)
            await window.model.load(about)
            #expect(window.model.rows == [] && window.model.failure == nil)
        }
    }

    @Test("a deleted page whose language went with it is a row with its address")
    func deletedPage() async throws {
        try await withWindow(files: [hola.file: "---\ntitle: Hola\nlang: es\n---\n"]) { window in
            await window.connect(about, to: hola)
            try FileManager.default.removeItem(at: window.source.appendingPathComponent(hola.file))
            await window.model.load(about)
            #expect(window.model.rows.map(\.name) == ["/blog/hola/"])
            #expect(window.model.rows.map(\.title) == [nil] && window.model.rows.map(\.obstacle) == [.missing])
        }
    }

    @Test("a file that can't be read is reported, and never replaced")
    func unreadable() async throws {
        try await withWindow(files: [PageTranslations.relativePath: "oops"]) { window in
            await window.model.load(about)
            #expect(window.model.rows == [] && window.model.failure != nil)
            await window.connect(about, to: acerca)
            #expect(window.model.sheetFailure != nil && window.saves.isEmpty)
        }
    }

    @Test("only a file of the open site is a page")
    func pageOfFile() async throws {
        try await withWindow { window in
            #expect(window.model.page(file: window.source.appendingPathComponent(about.file), route: "/about") == about)
            #expect(window.model.page(file: URL(fileURLWithPath: "/elsewhere/about.astro"), route: "/about") == nil)
            await window.model.load(nil)
            #expect(window.model.page == nil && window.model.rows == [])
        }
    }
}
