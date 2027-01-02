import Foundation
import Testing
@testable import AnglesiteCore

/// What of a copied website can be in a new site (#1615). All websites here are invented.
@Suite("The content of a copied website")
struct CopiedSiteTests {
    private func page(
        _ path: String, _ text: String = "Words.", title: String? = nil, kind: PageCapture.Kind? = nil, canonical: String? = nil, lang: String? = "en",
        images: [String] = [], tags: [String] = [], mf2: String? = nil, menu: [ImportedMenu.Link] = [], forms: [CapturedForm] = []
    ) -> PageCapture {
        PageCapture(
            extraction: ExtractionRecord(
                title: title ?? path, byline: "Ana", publishedISO: nil, lang: lang, canonical: canonical, markdown: text, excerpt: "About \(path)",
                images: images, mf2JSON: mf2),
            address: "https://old.example" + path, documentTitle: "\(title ?? path) | Old Pots", tags: tags, kind: kind, menu: menu, forms: forms)
    }

    private func site(_ pages: PageCapture..., feeds: [CapturedFeed] = []) -> CopiedSite {
        CopiedSite(url: URL(string: "https://old.example/")!, pages: pages, feeds: feeds)
    }

    private func routes(_ content: ResolvedContent) -> [String: String] {
        Dictionary(uniqueKeysWithValues: ContentClassifier.classify(content, now: Date(timeIntervalSince1970: 0)).map {
            (String($0.item.sourceURL.dropFirst("https://old.example".count)), RedirectsEmitter.servedPath(for: $0.destination))
        })
    }

    @Test("Posts, pages and the home page get their places")
    func places() throws {
        let content = site(
            page("/", "Welcome.", title: "Home"), page("/about", lang: "fr"), page("/news/kiln", kind: .post, tags: ["Clay"]),
            page("/2024/05/old-post"), page("/blog/terms", kind: .page)).content()
        #expect(routes(content) == [
            "/": "/", "/about": "/about/", "/news/kiln": "/blog/kiln/", "/2024/05/old-post": "/blog/old-post/", "/blog/terms": "/blog/terms/",
        ])
        let items = Dictionary(uniqueKeysWithValues: content.items.map { ($0.sourceURL, $0) })
        let post = try #require(items["https://old.example/news/kiln"])
        #expect(post.tags == ["Clay"] && post.author == "Ana" && post.lang == nil)
        #expect(items["https://old.example/blog/terms"]?.author == nil)
        #expect(items["https://old.example/about"]?.lang == "fr")
        // "Home" says nothing to a search engine, and the window has the name of the site.
        let home = try #require(items["https://old.example/"])
        #expect(home.isHomePage && home.markdown == "Welcome.")
        #expect(content.homepage?.extraction.title == "Home | Old Pots")
    }

    @Test("A list of posts stays behind, and a page that looks like one doesn't")
    func lists() {
        let content = site(
            page("/", "[A](/stories/a) [B](https://old.example/stories/b) [About](https://old.example/about)", kind: .list), page("/journal", kind: .list), page("/stories", kind: .list), page("/stories/a", kind: .post),
            page("/stories/b", kind: .post), page("/shop/category/cups", kind: .list), page("/team", kind: .list), page("/tag/clay")).content()
        #expect(Set(content.items.map(\.sourceURL)) == Set(["/stories/a", "/stories/b", "/team"].map { "https://old.example" + $0 }))
        #expect(Set(content.skippedURLs) == Set(["/", "/journal", "/stories", "/shop/category/cups", "/tag/clay"].map { "https://old.example" + $0 }))
    }

    @Test("A wrong main address doesn't hide a page")
    func canonical() {
        let content = site(
            page("/"), page("/a", canonical: "https://old.example/"), page("/b", canonical: "https://other.example/b"),
            page("/c?x=1", canonical: "https://old.example/c"), page("/c", canonical: "https://old.example/c")).content()
        #expect(Set(content.items.map(\.sourceURL)) == Set(["/", "/a", "/b", "/c"].map { "https://old.example" + $0 }))
    }

    @Test("A feed gives the date, and the page gives the text")
    func feed() throws {
        let feed = "<rss><channel><item><link>https://old.example/kiln</link><title>Kiln!</title><pubDate>Wed, 01 May 2024 10:00:00 GMT</pubDate><description>Short</description></item></channel></rss>"
        let content = site(page("/"), page("/kiln", "All of it."), feeds: [CapturedFeed(url: "https://old.example/feed", body: feed)]).content()
        let post = try #require(content.items.first { $0.sourceURL.hasSuffix("/kiln") })
        #expect(post.title == "Kiln!" && post.markdown == "All of it." && post.hint == .wpPost)
        #expect(post.published == ISO8601Timestamp.date(from: "2024-05-01T10:00:00Z"))
    }

    @Test("A page with a microformat keeps its links and pictures")
    func microformats() throws {
        func entry(_ properties: String) -> String { #"{"items":[{"type":["h-entry"],"properties":{\#(properties)}}]}"# }
        let content = site(
            page("/"), page("/note", "Hi [there](https://old.example/about).", mf2: entry(#""content":[{"html":"<p>Hi there.</p>","value":"Hi there."}]"#)),
            page("/hello", mf2: entry(#""name":["Hello"],"content":[{"html":"x","value":"x"}]"#)),
            page("/about", kind: .page, mf2: entry(#""name":["About"]"#))).content()
        #expect(routes(content) == ["/": "/", "/note": "/notes/note/", "/hello": "/blog/hello/", "/about": "/about/"])
        let note = try #require(content.items.first { $0.sourceURL.hasSuffix("/note") })
        #expect(note.title == nil && note.markdown.contains("[there]"))
    }

    private func feed(_ path: String, _ items: String) -> CapturedFeed {
        CapturedFeed(url: "https://old.example" + path, body: "<rss><channel>\(items)</channel></rss>")
    }

    @Test("A post keeps its date from its own page", arguments: [
        ("2021-05-01T10:00:00+00:00", "2021-05-01T10:00:00Z"), ("2021-05-01", "2021-05-01T12:00:00Z"), ("2021-05-01 10:30", "2021-05-01T10:30:00Z"),
    ])
    func dates(written: String, date: String) throws {
        var post = page("/kiln", kind: .post, mf2: #"{"items":[{"type":["h-entry"],"properties":{"name":["Kiln"],"content":[{"html":"x","value":"x"}]}}]}"#)
        post.extraction.publishedISO = written
        #expect(site(page("/"), post).content().items.first?.published == ISO8601Timestamp.date(from: date))
    }

    @Test("A post with other posts under it isn't a list, and a home page with cards stays")
    func cards() {
        let content = site(
            page("/", "Welcome. [Classes](https://old.example/classes)", kind: .list), page("/blog/kiln", kind: .list), page("/blog", kind: .list),
            page("/blog/page/2", kind: .list)).content()
        #expect(Set(content.items.map(\.sourceURL)) == ["https://old.example/", "https://old.example/blog/kiln"])
        #expect(Set(content.skippedURLs) == ["https://old.example/blog", "https://old.example/blog/page/2"])

        let blog = site(
            page("/", "[A](https://old.example/a) [B](http://www.old.example/b/)", kind: .list), page("/a", kind: .post), page("/b", kind: .post)).content()
        #expect(blog.skippedURLs == ["https://old.example/"] && blog.items.count == 2 && blog.homepage != nil)
    }

    @Test("An address with another scheme or with www is the same page")
    func schemes() throws {
        let entry = "<item><link>http://old.example/kiln/</link><title>Kiln!</title><pubDate>Wed, 01 May 2024 10:00:00 GMT</pubDate></item>"
        let content = site(
            page("/", canonical: "http://old.example/"),
            page("/kiln", mf2: #"{"items":[{"type":["h-entry"],"properties":{"name":["Kiln"],"url":["http://www.old.example/kiln"]}}]}"#),
            feeds: [feed("/feed", entry)]).content()
        #expect(routes(content) == ["/": "/", "/kiln": "/blog/kiln/"])
        #expect(content.problems.isEmpty && content.homepage != nil)
        #expect(content.items.first?.title == "Kiln!" && content.items.first?.published != nil)
    }

    @Test("A comment doesn't name a post")
    func comments() {
        let comment = "<item><link>https://old.example/kiln#comment-5</link><title>Comment on Kiln by Bob</title><pubDate>Wed, 01 May 2024 10:00:00 GMT</pubDate></item>"
        let content = site(page("/"), page("/kiln", title: "Kiln"), feeds: [feed("/comments/feed/", comment), feed("/feed", comment)]).content()
        #expect(content.items.first?.title == "Kiln" && content.items.first?.published == nil)
    }

    @Test("A post keeps its title when its theme doesn't mark it, and a page about the writer stays")
    func titles() {
        let marked = #"{"items":[{"type":["h-entry"],"properties":{"content":[{"html":"x","value":"x"}]}}]}"#
        let content = site(
            page("/"), page("/kiln", title: "Kiln", kind: .post, mf2: marked), page("/author", title: "About the author"), page("/author/ana")).content()
        #expect(content.items.first { $0.sourceURL.hasSuffix("/kiln") }?.title == "Kiln")
        #expect(content.items.contains { $0.sourceURL.hasSuffix("/author") })
        #expect(content.skippedURLs == ["https://old.example/author/ana"])
    }

    @Test("A page that describes another one, and pages that all name the same main address")
    func wrongAddresses() {
        func teaser(_ address: String) -> String {
            #"{"items":[{"type":["h-entry"],"properties":{"url":["\#(address)"],"photo":["https://old.example/a.jpg"]}}]}"#
        }
        let content = site(
            page("/", mf2: teaser("https://old.example/kiln")), page("/kiln", kind: .post),
            page("/a", "One.", canonical: "https://old.example/start"), page("/b", "Two.", canonical: "https://old.example/start")).content()
        #expect(routes(content) == ["/": "/", "/kiln": "/blog/kiln/", "/a": "/a/", "/b": "/b/"])
    }

    @Test("A page without text is a problem, and files come over")
    func files() throws {
        let content = site(
            page("/"), page("/empty", ""), page("/picture", "", images: ["https://old.example/a.jpg"]), page("/menu", "[Menu](https://old.example/files/menu.pdf)")).content()
        #expect(content.problems.map(\.sourceURL) == ["https://old.example/empty"])
        #expect(content.items.count == 3)
        #expect(content.items.flatMap(\.files) == ["https://old.example/files/menu.pdf"])
    }

    @Test("The menu of the home page, and each form once")
    func rest() {
        let links = [ImportedMenu.Link(label: "About", url: "https://old.example/about")]
        let form = CapturedForm(title: "Write to us", fields: [.init(label: "Name", type: "text", isRequired: true)])
        let copy = site(page("/about", menu: links, forms: [form]), page("/", forms: [CapturedForm(title: "News", fields: form.fields)]))
        #expect(copy.menu == ImportedMenu(siteURL: "https://old.example/", links: links))
        #expect(copy.forms == [CopiedSite.Form(page: "https://old.example/about", form: form)])
        #expect(site(page("/")).menu == nil)
    }

    @Test("The engine's record of a page can be read")
    func engine() throws {
        let json = """
            {"extraction":{"title":null,"byline":null,"publishedISO":null,"lang":"en","canonical":null,"markdown":"Hi","excerpt":null,"images":[],"mf2JSON":null,"feedLinks":[]},
            "address":"https://old.example/","documentTitle":"Old Pots","links":["https://old.example/a"],"tags":[],"kind":null,"isLocked":false,
            "menu":[{"label":"A","url":null,"links":[{"label":"B","url":"https://old.example/b","links":[]}]}],
            "look":{"background":"#ffffff","text":"#111111","accent":null,"headingFont":null,"bodyFont":"Open Sans"},
            "forms":[{"title":null,"fields":[{"label":"Name","type":"text","isRequired":true,"options":[]}]}]}
            """
        let page = try JSONDecoder().decode(PageCapture.self, from: Data(json.utf8))
        #expect(page.menu[0].links[0].label == "B" && page.look.bodyFont == "Open Sans" && page.forms[0].fields[0].isRequired)
    }
}
