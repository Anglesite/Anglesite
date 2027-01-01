import Foundation
import Testing
@testable import AnglesiteCore

/// A draft translation (#2947). The rule that matters most: nothing of it is in the site's files before
/// a person checked it.
@Suite("Draft translations")
struct TranslationDraftTests {
    typealias Page = PageTranslationsEditor.Page

    private static let about = Page(path: "/about/", file: "src/pages/about.astro")
    private static let visit = Page(path: "/info/visit/", file: "src/pages/info/visit.md")
    private static let hello = Page(path: "/blog/hello/", file: "src/content/blog/hello.md")

    private struct Site {
        let root: URL
        var source: URL { root.appendingPathComponent("Source") }
        var translator: PageTranslator { PageTranslator(sourceDirectory: source) }
        var store: TranslationDraftStore { TranslationDraftStore(configDirectory: root.appendingPathComponent("Config")) }

        func write(_ path: String, _ text: String) throws {
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        /// Every file of the site with its text.
        func files() throws -> [String: String] {
            try FileManager.default.subpathsOfDirectory(atPath: source.path).reduce(into: [:]) { files, path in
                files[path] = try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8)
            }
        }

        /// A draft that has each text with the language in front.
        func draft(of page: Page, _ language: String = "es", path: String? = nil) async throws -> TranslationDraft {
            let text = try #require(translator.text(of: page))
            return .init(
                file: page.file, language: language, path: path ?? translator.suggestedPath(for: page, language: language),
                texts: try await PageTranslator.draft(of: text) { texts in texts.map { AttributedString("\(language) ") + $0 } })
        }

        /// The files that adding a translation writes.
        func add(_ page: Page, _ language: String = "es", path: String? = nil) async throws -> [String: String] {
            let changes = try translator.changes(adding: try await draft(of: page, language, path: path), of: page, in: "en").changes
            #expect(changes.allSatisfy { ((try? files()[$0.relativePath]) ?? nil) == $0.before })
            return Dictionary(uniqueKeysWithValues: changes.map { ($0.relativePath, $0.after) })
        }
    }

    /// The template's own collections, so that the test fails when they stop leaving out drafts.
    private static let contentConfig = try? String(
        contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template/src/content.config.ts"), encoding: .utf8)

    private func withSite(_ files: [String: String] = [:], _ body: (Site) async throws -> Void) async throws {
        let site = Site(root: FileManager.default.temporaryDirectory.appendingPathComponent("TranslationDraft-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: site.root) }
        let all = [
            ".site-config": "LANG=en\n",
            "src/layouts/BaseLayout.astro": "<slot />",
            "src/assets/loaf.jpg": "",
            "src/content.config.ts": try #require(Self.contentConfig),
            Self.about.file: """
                ---
                import BaseLayout from "../layouts/BaseLayout.astro";
                const posts = import.meta.glob("../content/blog/*.md");
                ---

                <BaseLayout title="About">
                  <h1>About</h1>
                  <p>See <a href="../info/visit/?a=1#top">how to visit</a> or <a href="/blog/">the blog</a>.</p>
                </BaseLayout>

                """,
            Self.visit.file: "---\nlayout: ../../layouts/BaseLayout.astro\ntitle: Visit\n---\n\n![Loaf](../../assets/loaf.jpg) [About](../../about/)\n",
            Self.hello.file: "---\ntitle: Hello\npubDate: 2026-01-02\nsyndication:\n  - https://example.social/1\ntags: [a]\n---\n\nHello [you](./x/).\n",
        ].merging(files) { _, new in new }
        for (path, text) in all { try site.write(path, text) }
        try await body(site)
    }

    // MARK: Nothing is public

    @Test("a draft is in Config and changes no file of the site")
    func draftStaysOutOfTheSite() async throws {
        try await withSite { site in
            let before = try site.files()
            for page in [Self.about, Self.visit, Self.hello] {
                try site.store.save(try await site.draft(of: page))
                try site.store.save(try await site.draft(of: page, "de"))
            }
            #expect(try site.files() == before)
            #expect(FileManager.default.fileExists(atPath: site.root.appendingPathComponent("Config/translation-drafts.json").path))
            // Nor does working out the changes write anything.
            _ = try await site.add(Self.about)
            #expect(try site.files() == before)
        }
    }

    @Test("keeps one draft for each page and language")
    func store() async throws {
        try await withSite { site in
            #expect(site.store.drafts(ofFile: Self.about.file) == [])
            var draft = try await site.draft(of: Self.about)
            try site.store.save(draft)
            try site.store.save(try await site.draft(of: Self.about, "de"))
            try site.store.save(try await site.draft(of: Self.visit))
            draft.texts[0].translation = "Sobre nosotros"
            try site.store.save(draft)
            #expect(site.store.drafts(ofFile: Self.about.file).map(\.language) == ["de", "es"])
            #expect(site.store.drafts(ofFile: Self.about.file).last == draft)
            try site.store.remove(draft.id)
            try site.store.remove("no such draft")
            #expect(site.store.drafts(ofFile: Self.about.file).map(\.language) == ["de"])
            #expect(site.store.drafts(ofFile: Self.visit.file).count == 1)
        }
    }

    @Test("a drafts file that can't be read is never replaced")
    func brokenStore() async throws {
        try await withSite { site in
            let config = site.root.appendingPathComponent("Config")
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            try "oops".write(to: config.appendingPathComponent(TranslationDraftStore.fileName), atomically: true, encoding: .utf8)
            let draft = try await site.draft(of: Self.about)
            #expect(throws: (any Error).self) { try site.store.save(draft) }
        }
    }

    // MARK: The new page

    @Test("a page gets its own address, its files and links still work, and the two are connected")
    func addsPage() async throws {
        try await withSite { site in
            let files = try await site.add(Self.about, path: "/es/sobre/nosotros/")
            #expect(Set(files.keys) == ["src/pages/es/sobre/nosotros.astro", "src/data/translations.json"])
            #expect(files["src/pages/es/sobre/nosotros.astro"] == """
                ---
                import BaseLayout from "../../../layouts/BaseLayout.astro";
                const posts = import.meta.glob("../../../content/blog/*.md");
                ---

                <BaseLayout title="es About">
                  <h1>es About</h1>
                  <p>es See <a href="/info/visit/?a=1#top">how to visit</a> or <a href="/blog/">the blog</a>.</p>
                </BaseLayout>

                """)
            #expect(files["src/data/translations.json"]?.contains(
                #"{ "path": "/es/sobre/nosotros/", "file": "src/pages/es/sobre/nosotros.astro", "lang": "es" }"#) == true)
        }
    }

    @Test("a Markdown page states its language, and keeps its layout and picture")
    func addsMarkdownPage() async throws {
        try await withSite { site in
            #expect(site.translator.suggestedPath(for: Self.visit, language: "pt-BR") == "/pt-br/info/visit/")
            #expect(!site.translator.startsAsDraft(Self.visit))
            let files = try await site.add(Self.visit)
            #expect(files["src/pages/es/info/visit.md"] == """
                ---
                layout: ../../../layouts/BaseLayout.astro
                title: "es Visit"
                lang: "es"
                ---

                ![es Loaf](../../../assets/loaf.jpg) [es About](/about/)

                """)
        }
    }

    @Test("a post is a draft in the site, beside the original and without its copies elsewhere")
    func addsPost() async throws {
        try await withSite { site in
            #expect(site.translator.startsAsDraft(Self.hello))
            let files = try await site.add(Self.hello)
            #expect(files["src/content/blog/hello-es.md"] == """
                ---
                title: "es Hello"
                pubDate: 2026-01-02
                tags: [a]
                draft: true
                lang: "es"
                ---

                es Hello [you](./x/).

                """)
            #expect(files["src/data/translations.json"]?.contains(#""path": "/blog/hello-es/""#) == true)
            try site.write("src/content/blog/hello-es.md", "")
            #expect(site.translator.suggestedPath(for: Self.hello, language: "es") == "/blog/hello-es-2/")
        }
    }

    @Test("a post with a folder or an address of its own gets another one")
    func addsPostWithFolder() async throws {
        try await withSite(["src/content/blog/one/index.md": "---\ntitle: One\nslug: first\n---\n\n![A](./a.jpg)\n", "src/content/blog/one/a.jpg": ""]) { site in
            let files = try await site.add(Page(path: "/blog/first/", file: "src/content/blog/one/index.md"))
            let text = try #require(files["src/content/blog/one-es/index.md"])
            #expect(text.contains("slug: \"first-es\""))
            #expect(text.contains("](../one/a.jpg)"))
        }
    }

    @Test("only references of a page move with it: not its code samples, its text or its words in quotes")
    func movesReferencesOnly() async throws {
        let body = """
            Run `./install.sh`, then type "../menu" or '../menu' for [the \"../menu\"](../menu/ "../x").

            ```sh
            cd '../site'
            ```

                cat "../indented"

            <p title="a">See <code>"../code"</code> and <a href="../menu/">this</a></p>

            <pre>"../pre"</pre>

            <script>import "../../scripts/x"; import.meta.glob("../../data/*.json");</script>

            [d]: ../menu/

            """
        try await withSite(["src/pages/info/setup.md": "---\ntitle: Setup\n---\n\n\(body)"]) { site in
            let files = try await site.add(Page(path: "/info/setup/", file: "src/pages/info/setup.md"))
            let text = try #require(files["src/pages/es/info/setup.md"])
            for kept in ["`./install.sh`", "\"../menu\" or '../menu'", "cd '../site'", "cat \"../indented\"", "\"../code\"", "\"../pre\""] {
                #expect(text.contains(kept), "\(kept)")
            }
            for moved in ["](/info/menu/ \"", "href=\"/info/menu/\"", "import \"../../../scripts/x\"", "glob(\"../../../data/*.json\")", "[d]: /info/menu/"] {
                #expect(text.contains(moved), "\(moved)")
            }
        }
    }

    @Test("front matter names the same files from another folder, with and without quotes")
    func movesFrontmatter() async throws {
        let frontmatter = """
            title: One
            cover: ./cover.jpg
            quoted: "./cover.jpg" # the front
            photos:
              - ./cover.jpg
              - src: ./cover.jpg
                alt: A cover
            flow: [./cover.jpg, "./cover.jpg"]
            note: See ./cover.jpg
            """
        try await withSite(["src/content/trips/one/index.md": "---\n\(frontmatter)\n---\n\nHi\n", "src/content/trips/one/cover.jpg": ""]) { site in
            let files = try await site.add(Page(path: "/trips/one/", file: "src/content/trips/one/index.md"))
            let text = try #require(files["src/content/trips/one-es/index.md"])
            #expect(text.components(separatedBy: "../one/cover.jpg").count == 7)
            #expect(text.contains("quoted: \"../one/cover.jpg\" # the front"))
            #expect(text.contains("note: See ./cover.jpg"))
        }
    }

    @Test("what the owner's accounts say about a post is translated too")
    func socialText() async throws {
        try await withSite([Self.hello.file: "---\ntitle: Hello\nposseText: A new post\nsocialText: Read it\n---\n\nHi\n"]) { site in
            let text = try #require(try await site.add(Self.hello)["src/content/blog/hello-es.md"])
            #expect(text.contains("posseText: \"es A new post\""))
            #expect(text.contains("socialText: \"es Read it\""))
        }
    }

    @Test("names the details of a page that stay as they are")
    func untranslatedKeys() {
        func keys(_ frontmatter: String) -> [String] { PageText(contents: "---\n\(frontmatter)\n---\n\nHi\n", file: "a.md").untranslatedKeys }
        #expect(keys("""
            title: A
            section: Cakes
            role: Baker
            lang: en-GB
            slug: a-b
            author: Ana Roe
            pubDate: Jan 2 2026
            draft: false
            rating: 5
            rsvp: interested
            image: /images/a.jpg
            photo: ./a.jpg
            file: photo.jpg
            url: https://example.com/a
            images: [/a.jpg, b.png]
            posse: [mastodon]
            """) == [])
        #expect(keys("tags: [bread, cake]\nlocation: Berlin\nitemReviewed: The long book\njobs:\n  - title: A\n    org: B") == [
            "tags", "location", "itemReviewed", "jobs",
        ])
    }

    @Test("the home page, and a language that the page's code states")
    func homePage() async throws {
        try await withSite(["src/pages/index.astro": "---\n---\n<BaseLayout\n  title=\"Home\"\n  lang=\"en\">\n</BaseLayout>\n"]) { site in
            let home = Page(path: "/", file: "src/pages/index.astro")
            #expect(site.translator.suggestedPath(for: home, language: "es") == "/es/")
            let files = try await site.add(home)
            #expect(files["src/pages/es.astro"] == "---\n---\n<BaseLayout\n  title=\"es Home\"\n  lang=\"es\">\n</BaseLayout>\n")
            #expect(files["src/data/translations.json"]?.contains("\"lang\"") == false)
        }
    }

    @Test("the translation of a page that is hidden from search engines is hidden too")
    func hidden() async throws {
        let config = RobotsConfig(noindex: [.init(path: "/about/", source: .page(file: Self.about.file))], disallow: [.init(path: "/x/")])
        try await withSite(["src/data/robots-config.json": RobotsConfigStore.serialized(config)]) { site in
            let text = try #require(try await site.add(Self.about)["src/data/robots-config.json"])
            let updated = RobotsConfigStore.read(text)
            #expect(updated.noindex.map(\.path) == ["/about/", "/es/about/"])
            #expect(updated.noindex.last?.source == .page(file: "src/pages/es/about.astro"))
            #expect(updated.disallow == config.disallow)
            #expect(try await site.add(Self.visit)["src/data/robots-config.json"] == nil)
        }
    }

    // MARK: Refusals

    @Test("never replaces a page of the owner", arguments: [
        "src/pages/es/about.astro", "src/pages/es/about.md", "src/pages/es/about/index.astro", "src/pages/es/about.ts",
    ])
    func addressTaken(file: String) async throws {
        try await withSite([file: "mine"]) { site in
            await #expect(throws: PageTranslator.Failure.addressTaken) { try await site.add(Self.about) }
        }
    }

    @Test("refuses an old draft, a text that lost a link and a language that the page has")
    func refuses() async throws {
        try await withSite { site in
            var draft = try await site.draft(of: Self.about)
            draft.texts[2].translation = "Sin enlaces"
            #expect(throws: PageTranslator.Failure.incomplete) { try site.translator.changes(adding: draft, of: Self.about, in: "en") }
            let english = try await site.draft(of: Self.about, "en")
            #expect(throws: PageTranslationsEditor.ConnectError.self) { try site.translator.changes(adding: english, of: Self.about, in: "en") }
            draft = try await site.draft(of: Self.about)
            try site.write(Self.about.file, "---\n---\n<p>New</p>")
            #expect(throws: PageTranslator.Failure.pageChanged) { try site.translator.changes(adding: draft, of: Self.about, in: "en") }
            try FileManager.default.removeItem(at: site.source.appendingPathComponent(Self.about.file))
            #expect(throws: PageTranslator.Failure.unreadable) { try site.translator.changes(adding: draft, of: Self.about, in: "en") }
            #expect(site.translator.text(of: Self.about) == nil)
        }
    }

    // MARK: Translating

    @Test("only new passages are translated again, and a lost link gets a second try in parts")
    func translates() async throws {
        let text = PageText(contents: "One\n\nTwo [link](/x/) end\n\nThree\n\nFour", file: "a.md")
        let calls = Calls()
        let known: [TranslationDraft.Text] = [.init(source: "One", translation: "Uno, by a person")]
        let result = try await PageTranslator.draft(of: text, known: known) { texts in
            let words = texts.map { String($0.characters) }
            await calls.add(words)
            return words.map { AttributedString($0 == "Four" ? "" : "es \($0.trimmingCharacters(in: .whitespaces))") }
        }
        #expect(await calls.all == [["Two link end", "Three", "Four"], ["Two ", "link", " end"]])
        #expect(result == [
            known[0], .init(source: "Two ⟦1 link⟧ end", translation: "es Two ⟦1 es link⟧ es end", isInParts: true),
            .init(source: "Three", translation: "es Three"), .init(source: "Four", translation: "Four", isUntranslated: true),
        ])
        // The one that had no translation gets another try.
        let again = try await PageTranslator.draft(of: text, known: result) { texts in
            await calls.add(texts.map { String($0.characters) })
            return texts.map { AttributedString("es ") + $0 }
        }
        #expect(await calls.all.last == ["Four"])
        #expect(again.last == .init(source: "Four", translation: "es Four"))
        #expect(again.dropLast() == result.dropLast())
    }

    @Test("the same words two times keep their two translations")
    func repeatedWords() async throws {
        let known: [TranslationDraft.Text] = [
            .init(source: "Open", translation: "Abierto"), .init(source: "Open", translation: "Abrir"),
        ]
        let text = PageText(contents: "Open\n\nNew\n\nOpen\n\nOpen", file: "a.md")
        #expect(PageTranslator.known(known, for: text).map { $0?.translation } == ["Abierto", nil, "Abrir", "Abrir"])
        let result = try await PageTranslator.draft(of: text, known: known) { $0 }
        #expect(result.map(\.translation) == ["Abierto", "New", "Abrir", "Abrir"])
    }

    private actor Calls {
        private(set) var all: [[String]] = []
        func add(_ texts: [String]) { all.append(texts) }
    }
}
