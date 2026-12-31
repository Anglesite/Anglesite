import Foundation
import Testing
@testable import AnglesiteCore

/// The connections between the translations of a page (#2947).
///
/// `src/lib/translations.test.ts` in the template reads the same file for the site's pages, so the two
/// must agree on what a page's file states.
@Suite("Page translations")
struct PageTranslationsTests {
    typealias Page = PageTranslationsEditor.Page

    private static let about = Page(path: "/about", file: "src/pages/about.astro")
    private static let acerca = Page(path: "/es/acerca-de/", file: "src/pages/es/acerca-de.astro")
    private static let apropos = Page(path: "/fr/a-propos/", file: "src/content/pages/fr/a-propos.md")

    /// A site in English with an About page in three languages, none of them connected.
    private func withSite(
        config: String? = "LANG=en\n", files: [String: String] = [:],
        _ body: (_ site: Site) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PageTranslations-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let site = Site(root: root)
        try site.write([
            Self.about.file: "<BaseLayout title=\"About\"></BaseLayout>\n",
            Self.acerca.file: "<BaseLayout title=\"Acerca de\"></BaseLayout>\n",
            Self.apropos.file: "---\ntitle: 'À propos'\n---\n\nBonjour\n",
        ])
        if let config { try site.write([".site-config": config]) }
        try site.write(files)
        try body(site)
    }

    private struct Site {
        let root: URL
        var editor: PageTranslationsEditor { PageTranslationsEditor(sourceDirectory: root) }

        func write(_ files: [String: String]) throws {
            for (path, text) in files {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
        }

        func save(_ changes: [PageTranslationsEditor.Change]) throws {
            try write(Dictionary(uniqueKeysWithValues: changes.map { ($0.relativePath, $0.after) }))
        }

        func text(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }

        func delete(_ page: Page) throws { try FileManager.default.removeItem(at: root.appendingPathComponent(page.file)) }

        /// The other pages of `page`, each as its language and address.
        func links(of page: Page) throws -> [String] { try editor.translations(of: page).map { "\($0.language ?? "?") \($0.path)" } }

        func connectAll() throws {
            try save(editor.connect(about, language: "en", to: acerca, language: "es"))
            try save(editor.connect(about, language: "en", to: apropos, language: "fr"))
        }
    }

    // MARK: Connecting

    @Test("connects two pages in one file, and each has the other")
    func connects() throws {
        try withSite { site in
            let changes = try site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es")
            #expect(changes == [.init(relativePath: "src/data/translations.json", before: nil, after: """
                {
                  "groups": [
                    [
                      { "path": "/about/", "file": "src/pages/about.astro" },
                      { "path": "/es/acerca-de/", "file": "src/pages/es/acerca-de.astro", "lang": "es" }
                    ]
                  ]
                }

                """)])
            try site.save(changes)
            #expect(try site.links(of: Self.about) == ["es /es/acerca-de/"])
            #expect(try site.links(of: Self.acerca) == ["en /about/"])
            #expect(try site.links(of: Self.apropos) == [])
        }
    }

    @Test("a page that can state its language does, and nothing else in it changes")
    func statesLanguage() throws {
        try withSite { site in
            let changes = try site.editor.connect(Self.about, language: "", to: Self.apropos, language: "fr-CA")
            #expect(changes.map(\.relativePath) == [Self.apropos.file, PageTranslations.relativePath])
            let page = try #require(changes.first)
            #expect(page.after.contains("title: 'À propos'\n") && page.after.hasSuffix("---\n\nBonjour\n"))
            #expect(page.after.components(separatedBy: "\n").count == page.before?.components(separatedBy: "\n").count.advanced(by: 1))
            #expect(!changes[1].after.contains("lang"))
            try site.save(changes)
            #expect(try site.links(of: Self.about) == ["fr-CA /fr/a-propos/"])
        }
    }

    @Test("a language that YAML would read as a word stays a language", arguments: ["no", "en", "zh-Hant"])
    func yamlWords(tag: String) throws {
        try withSite(config: "LANG=de\n") { site in
            try site.save(site.editor.connect(Self.about, language: "de", to: Self.apropos, language: tag))
            #expect(site.editor.language(of: Self.apropos) == tag)
        }
    }

    @Test("a collection that refuses the field keeps the language in the connections")
    func refusedField() throws {
        let post = Page(path: "/notas/hola/", file: "src/content/notes/hola.md")
        try withSite(files: [
            post.file: "---\ntitle: Hola\n---\n",
            "src/content.config.ts": """
                import { defineCollection, z } from "astro:content";
                const notes = defineCollection({ schema: z.object({ title: z.string() }).strict() });
                export const collections = { notes };
                """,
        ]) { site in
            let changes = try site.editor.connect(Self.about, language: "en", to: post, language: "es")
            #expect(changes.map(\.relativePath) == [PageTranslations.relativePath])
            try site.save(changes)
            #expect(try site.links(of: Self.about) == ["es /notas/hola/"])
        }
    }

    @Test("a third language joins, and every page has the other two")
    func thirdLanguage() throws {
        try withSite { site in
            try site.connectAll()
            #expect(try site.links(of: Self.about) == ["es /es/acerca-de/", "fr /fr/a-propos/"])
            #expect(try site.links(of: Self.acerca) == ["en /about/", "fr /fr/a-propos/"])
            #expect(try site.links(of: Self.apropos) == ["en /about/", "es /es/acerca-de/"])
            #expect(try PageTranslations.read(under: site.root).groups.count == 1)
        }
    }

    @Test("two sets become one when a page of each is connected")
    func joinsSets() throws {
        let german = Page(path: "/de/ueber/", file: "src/pages/de/ueber.astro")
        try withSite(files: [german.file: "<BaseLayout title=\"Über\" lang=\"de\"></BaseLayout>"]) { site in
            try site.save(site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es"))
            try site.save(site.editor.connect(Self.apropos, language: "fr", to: german, language: "de"))
            try site.save(site.editor.connect(Self.acerca, language: "es", to: german, language: "de"))
            #expect(try PageTranslations.read(under: site.root).groups.map { $0.map(\.path) }
                == [["/about/", "/es/acerca-de/", "/fr/a-propos/", "/de/ueber/"]])
        }
    }

    @Test("connecting the same pages again changes nothing")
    func again() throws {
        try withSite { site in
            try site.connectAll()
            #expect(try site.editor.connect(Self.acerca, language: "es", to: Self.apropos, language: "fr") == [])
        }
    }

    @Test("a connection that was typed with only an address gets the page's file")
    func typedByHand() throws {
        try withSite(files: [
            PageTranslations.relativePath: #"{ "groups": [ [ { "path": "/about" }, { "path": "/es/acerca-de/", "lang": "es" } ] ] }"#,
        ]) { site in
            #expect(try site.links(of: Self.about) == ["es /es/acerca-de/"])
            try site.save(site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es"))
            #expect(try PageTranslations.read(under: site.root).groups == [[
                .init(path: "/about/", file: Self.about.file), .init(path: "/es/acerca-de/", file: Self.acerca.file, lang: "es"),
            ]])
        }
    }

    // MARK: The file's text

    /// A file that somebody wrote: two groups, one-line entries, and members that the app doesn't know.
    private static let byHand = """
        {
          "note": "Ask Ana, [she] knows: \\"es\\"",
          "groups": [
            [
              { "path": "/about/", "file": "src/pages/about.astro", "by": "Ana" },
              { "lang": "es", "path": "/es/acerca-de/", "file": "src/pages/es/acerca-de.astro" }
            ],
            [ { "path": "/menu/" },   { "path": "/es/carta/", "lang": "es" } ]
          ]
        }

        """

    private func text(after change: (Site) throws -> [PageTranslationsEditor.Change], from text: String = byHand) throws -> String {
        var after = ""
        try withSite(files: [PageTranslations.relativePath: text]) { site in
            try site.save(change(site))
            after = try site.text(PageTranslations.relativePath)
        }
        return after
    }

    @Test("a new language is one new line, and every other line stays as it was written")
    func addsOneLine() throws {
        let after = try text { try $0.editor.connect(Self.about, language: "en", to: Self.apropos, language: "fr") }
        #expect(after == Self.byHand.replacingOccurrences(
            of: "acerca-de.astro\" }\n",
            with: "acerca-de.astro\" },\n      { \"path\": \"/fr/a-propos/\", \"file\": \"src/content/pages/fr/a-propos.md\" }\n"))
    }

    @Test("a new group goes after the others")
    func addsGroup() throws {
        let german = Page(path: "/ueber/", file: "src/pages/ueber.astro")
        let after = try text {
            try $0.write([german.file: "<BaseLayout></BaseLayout>"])
            return try $0.editor.connect(german, language: "de", to: Self.apropos, language: "fr")
        }
        #expect(after == Self.byHand.replacingOccurrences(of: "\"es\" } ]\n", with: """
            "es" } ],
                [
                  { "path": "/ueber/", "file": "src/pages/ueber.astro", "lang": "de" },
                  { "path": "/fr/a-propos/", "file": "src/content/pages/fr/a-propos.md" }
                ]

            """))
    }

    @Test("a disconnected page takes only its line, or its group when nothing is left to connect")
    func removesLines() throws {
        let removed = try text { try $0.editor.disconnect(path: "/es/carta/", from: Page(path: "/menu/", file: "src/pages/menu.astro")) }
        #expect(removed == Self.byHand.replacingOccurrences(
            of: "[ { \"path\": \"/menu/\" },   { \"path\": \"/es/carta/\", \"lang\": \"es\" } ]",
            with: "[\n      { \"path\": \"/es/carta/\", \"lang\": \"es\" }\n    ]"))
        // The page keeps its language, in a group of its own.
        let moved = try text { try $0.editor.disconnect(path: "/es/acerca-de/", from: Self.about) }
        #expect(moved.contains("[ { \"path\": \"/menu/\" },   { \"path\": \"/es/carta/\", \"lang\": \"es\" } ]"))
        #expect(moved.contains("{ \"lang\": \"es\", \"path\": \"/es/acerca-de/\", \"file\": \"src/pages/es/acerca-de.astro\" }"))
        #expect(!moved.contains("about.astro"))
    }

    @Test("a change that changes nothing leaves the file alone")
    func changesNothing() throws {
        #expect(try text { try $0.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es") } == Self.byHand)
        #expect(try text { try $0.editor.disconnect(path: "/gone/", from: Self.about) } == Self.byHand)
    }

    @Test("a language changes in its own entry, which keeps the rest", arguments: ["\n", "\r\n"])
    func changesEntry(lineBreak: String) throws {
        let byHand = Self.byHand.replacingOccurrences(of: "\n", with: lineBreak)
        let after = try text(after: { try $0.editor.connect(Self.about, language: "it", to: Self.acerca, language: "en") }, from: byHand)
        #expect(after == byHand.replacingOccurrences(of: "\"by\": \"Ana\" }", with: "\"by\": \"Ana\", \"lang\": \"it\" }")
            .replacingOccurrences(of: "{ \"lang\": \"es\", \"path\": \"/es/acerca-de/\"", with: "{ \"path\": \"/es/acerca-de/\""))
    }

    @Test("a file on one line stays on one line")
    func oneLine() throws {
        let after = try text(
            after: { try $0.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es") },
            from: #"{"groups":[[{"path":"/menu/"},{"path":"/es/carta/","lang":"es"}]]}"#)
        #expect(!after.contains("\n"))
        #expect(after.hasPrefix(#"{"groups":[[{"path":"/menu/"},{"path":"/es/carta/","lang":"es"}],"#))
    }

    // MARK: What can't be connected

    @Test("two pages in one language can't be connected, and the first one is named")
    func sameLanguage() throws {
        try withSite { site in
            #expect(throws: PageTranslationsEditor.ConnectError.sameLanguage(tag: "en", file: Self.about.file)) {
                try site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "en")
            }
            try site.save(site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es"))
            #expect(throws: PageTranslationsEditor.ConnectError.sameLanguage(tag: "ES", file: Self.acerca.file)) {
                try site.editor.connect(Self.about, language: "en", to: Self.apropos, language: "ES")
            }
        }
    }

    @Test("a page whose code states a language keeps it", arguments: [
        #"<BaseLayout title="A > B" lang="es">"#, "<BaseLayout\n  lang='es'\n  title={title}>", #"<BaseLayout lang={"es"}>"#,
    ])
    func fixedLanguage(layout: String) throws {
        try withSite(files: [Self.acerca.file: layout + "</BaseLayout>"]) { site in
            #expect(site.editor.language(of: Self.acerca) == "es")
            #expect(site.editor.isLanguageFixed(of: Self.acerca))
            #expect(!site.editor.isLanguageFixed(of: Self.about))
            #expect(throws: PageTranslationsEditor.ConnectError.statesOtherLanguage(file: Self.acerca.file)) {
                try site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "it")
            }
            let changes = try site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es")
            #expect(changes.map { $0.after.contains("lang") } == [false])
        }
    }

    @Test("a file that can't be read is never replaced")
    func unreadable() throws {
        try withSite(files: [PageTranslations.relativePath: "{ \"groups\": [ oops ] }"]) { site in
            #expect(throws: (any Error).self) { try site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es") }
            #expect(throws: (any Error).self) { try site.editor.disconnect(path: "/about/", from: Self.about) }
            #expect(site.editor.language(of: Self.about) == "en")
        }
    }

    // MARK: Pages that change later

    @Test("says why visitors don't see a page")
    func obstacles() throws {
        try withSite { site in
            try site.connectAll()
            try site.write([Self.apropos.file: "---\ntitle: À propos\nlang: fr\ndraft: true\n---\n"])
            try site.delete(Self.acerca)
            #expect(try site.editor.translations(of: Self.about).map(\.obstacle) == [.missing, .draft])
        }
    }

    @Test("a deleted page that stated its own language has none, and stays connected for its return")
    func deletedWithItsLanguage() throws {
        try withSite { site in
            try site.connectAll()
            let apropos = try site.text(Self.apropos.file)
            try site.delete(Self.apropos)
            #expect(try site.links(of: Self.about) == ["es /es/acerca-de/", "? /fr/a-propos/"])

            let german = Page(path: "/ueber/", file: "src/pages/ueber.astro")
            try site.write([german.file: "<BaseLayout></BaseLayout>"])
            try site.save(site.editor.connect(Self.about, language: "en", to: german, language: "de"))
            try site.write([Self.apropos.file: apropos])
            #expect(try site.links(of: Self.about) == ["es /es/acerca-de/", "fr /fr/a-propos/", "de /ueber/"])
        }
    }

    @Test("of two pages in one language, only the first counts")
    func laterSameLanguage() throws {
        try withSite { site in
            try site.connectAll()
            try site.write([Self.apropos.file: "---\ntitle: Acerca\nlang: es\n---\n"])
            #expect(try site.editor.translations(of: Self.about).map(\.obstacle) == [nil, .sameLanguage])
        }
    }

    @Test("a new page takes the place of a deleted one in its language")
    func replacesDeleted() throws {
        let new = Page(path: "/es/nosotros/", file: "src/pages/es/nosotros.astro")
        try withSite(files: [new.file: "<BaseLayout></BaseLayout>"]) { site in
            try site.connectAll()
            try site.delete(Self.acerca)
            try site.save(site.editor.connect(Self.about, language: "en", to: new, language: "es"))
            #expect(try site.links(of: Self.about) == ["fr /fr/a-propos/", "es /es/nosotros/"])
        }
    }

    // MARK: Disconnecting

    @Test("a disconnected page leaves the others connected and keeps its language")
    func disconnects() throws {
        try withSite { site in
            try site.connectAll()
            try site.save(site.editor.disconnect(path: Self.acerca.path, from: Self.about))
            #expect(try site.links(of: Self.about) == ["fr /fr/a-propos/"])
            #expect(try site.links(of: Self.acerca) == [])
            #expect(site.editor.language(of: Self.acerca) == "es")

            try site.save(site.editor.disconnect(path: Self.apropos.path, from: Self.about))
            #expect(try PageTranslations.read(under: site.root).groups == [
                [.init(path: Self.acerca.path, file: Self.acerca.file, lang: "es")],
            ])
        }
    }

    @Test("a deleted page can be disconnected, and leaves nothing behind")
    func disconnectsDeleted() throws {
        try withSite { site in
            try site.save(site.editor.connect(Self.about, language: "en", to: Self.acerca, language: "es"))
            try site.delete(Self.acerca)
            try site.save(site.editor.disconnect(path: Self.acerca.path, from: Self.about))
            #expect(try PageTranslations.read(under: site.root).groups == [])
            #expect(try site.editor.disconnect(path: Self.acerca.path, from: Self.about) == [])
        }
    }

    // MARK: The site's layout

    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    /// The template's layout and each theme pack's.
    private static let layouts = ["src/layouts/BaseLayout.astro"]
        + ["astropaper", "astroplate", "astrowind", "cactus", "starfolio"].map { "packs/\($0)/src/layouts/BaseLayout.astro" }

    @Test("an older layout gets exactly the template's lines", arguments: layouts)
    func olderLayout(path: String) throws {
        let current = try String(contentsOf: Self.template.appendingPathComponent(path), encoding: .utf8)
        var older = current
        for edit in PageTranslationsEditor.layoutEdits {
            #expect(older.components(separatedBy: edit.new).count == 2)
            older = older.replacingOccurrences(of: edit.new, with: edit.old)
        }
        #expect(!older.contains("ranslations") && !older.contains("LanguageLinks"))

        try withSite(files: [PageTranslationsEditor.layoutPath: older]) { site in
            // The app adds the files that the layout loads first. Without them the site can't be built.
            #expect(site.editor.layout() == .ownersOwn)
            try site.write(["src/lib/LanguageLinks.astro": "", "src/lib/translations.ts": ""])
            #expect(site.editor.layout() == .older(.init(
                relativePath: PageTranslationsEditor.layoutPath, before: older, after: current)))
            try site.write([PageTranslationsEditor.layoutPath: current])
            #expect(site.editor.layout() == .showsLinks)
        }
    }

    @Test("an owner's own layout stays as it is")
    func ownersOwnLayout() throws {
        try withSite(files: [
            PageTranslationsEditor.layoutPath: "<html><slot /></html>\n",
            "src/lib/LanguageLinks.astro": "", "src/lib/translations.ts": "",
        ]) { site in
            #expect(site.editor.layout() == .ownersOwn)
        }
    }

    // MARK: Words

    @Test("a language's name has the country only when another page needs it")
    func names() {
        let english = Locale(identifier: "en_US")
        #expect(PageTranslationsEditor.languageName("es", locale: english) == "Spanish")
        #expect(PageTranslationsEditor.languageName("fr-CA", among: ["en-US", "fr-CA"], locale: english) == "French")
        #expect(PageTranslationsEditor.languageName("fr-CA", among: ["fr", "fr-CA"], locale: english) == "French (Canada)")
        #expect(PageTranslationsEditor.languageName("", locale: english) == "")
    }
}
