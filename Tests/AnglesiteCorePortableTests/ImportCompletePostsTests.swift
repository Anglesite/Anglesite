import Foundation
import Testing
@testable import AnglesiteCore

/// What a post brings with it from an export file (#1615): its writer, tags and main picture. Also the
/// home page, and more than one file for a site.
@Suite("Import of complete posts")
struct ImportCompletePostsTests {
    /// Gives each text back as it is, with the pictures in it.
    private struct PlainConverter: ImportHTMLConverter {
        func convert(html: String) async -> (markdown: String, images: [String]) {
            (html, html.matches(of: #/src="([^"]+)"/#).map { String($0.output.1) })
        }
    }

    private static func file(_ items: String, link: String = "https://old.example") -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <rss xmlns:content="c" xmlns:excerpt="e" xmlns:dc="d" xmlns:wp="w"><channel>
        <title>Harbor Lane</title><link>\(link)</link>
        <wp:author><wp:author_login><![CDATA[ada]]></wp:author_login><wp:author_email><![CDATA[ada@old.example]]></wp:author_email><wp:author_display_name><![CDATA[Ada &amp; Co]]></wp:author_display_name></wp:author>
        <wp:author><wp:author_login><![CDATA[sam@old.example]]></wp:author_login><wp:author_email><![CDATA[sam@old.example]]></wp:author_email><wp:author_display_name><![CDATA[sam@old.example]]></wp:author_display_name></wp:author>
        <wp:author><wp:author_login><![CDATA[kim]]></wp:author_login><wp:author_display_name><![CDATA[Kim]]></wp:author_display_name></wp:author>
        <wp:author><wp:author_login><![CDATA[gone]]></wp:author_login><wp:author_display_name><![CDATA[Guest User]]></wp:author_display_name></wp:author>
        \(items)
        </channel></rss>
        """.utf8)
    }

    private static func item(
        _ link: String, type: String = "post", title: String = "Title", text: String = "Text.", creator: String = "ada", more: String = ""
    ) -> String {
        """
        <item><title>\(title)</title><link>\(link)</link><dc:creator><![CDATA[\(creator)]]></dc:creator>
        <content:encoded><![CDATA[\(text)]]></content:encoded>
        <wp:post_date_gmt>2024-05-01 10:00:00</wp:post_date_gmt><wp:status>publish</wp:status>
        <wp:post_type>\(type)</wp:post_type>\(more)</item>
        """
    }

    private static func picture(id: Int, _ url: String, words: String = "") -> String {
        """
        <item><title>p</title><link>https://old.example/p\(id)</link><wp:post_id>\(id)</wp:post_id><wp:status>inherit</wp:status>
        <wp:post_type>attachment</wp:post_type><wp:attachment_url><![CDATA[\(url)]]></wp:attachment_url>
        <wp:postmeta><wp:meta_key>_wp_attachment_image_alt</wp:meta_key><wp:meta_value><![CDATA[\(words)]]></wp:meta_value></wp:postmeta></item>
        """
    }

    private static func meta(_ key: String, _ value: String) -> String {
        "<wp:postmeta><wp:meta_key>\(key)</wp:meta_key><wp:meta_value>\(value)</wp:meta_value></wp:postmeta>"
    }

    private static func items(_ files: Data...) async throws -> [ImportItem] {
        await WXRRung.items(from: try files.map { try WXRParser.parse($0) }, convert: PlainConverter()).items
    }

    private static func emission(_ item: ImportItem) -> ImportFileEmission {
        let classified = ContentClassifier.classify(
            ResolvedContent(items: [item], homepage: nil, skippedURLs: [], problems: []), now: .distantPast)
        return ImportEmitter.emission(for: classified[0], now: .distantPast)
    }

    @Test("A writer comes with the name that the old site showed, and never with a sign-in name")
    func writers() async throws {
        let items = try await Self.items(Self.file(
            ["ada", "sam@old.example", "kim", "gone", "nobody"].map { Self.item("https://old.example/\($0.prefix(3))", creator: $0) }.joined()))
        #expect(items.map(\.author) == ["Ada & Co", nil, nil, nil, nil])
        #expect(Self.emission(items[0]).contents.contains("author: \"Ada & Co\"\n"))
        for item in items.dropFirst() {
            #expect(!Self.emission(item).contents.contains("author"))
        }
    }

    @Test("Tags and categories become the post's tags, each once")
    func tags() async throws {
        let items = try await Self.items(Self.file(Self.item("https://old.example/a", more: """
            <category domain="category" nicename="uncategorized"><![CDATA[Uncategorized]]></category>
            <category domain="category" nicename="clay-kilns"><![CDATA[Clay &amp; kilns]]></category>
            <category domain="post_tag" nicename="how-to"><![CDATA[How to]]></category>
            <category domain="post_tag" nicename="how-to-2"><![CDATA[how to]]></category>
            <category domain="post_format" nicename="post-format-aside"><![CDATA[Aside]]></category>
            """) + Self.item("https://old.example/b")))
        #expect(items.map(\.tags) == [["Clay & kilns", "How to"], []])
        #expect(Self.emission(items[0]).contents == """
            ---
            title: "Title"
            pubDate: 2024-05-01
            author: "Ada & Co"
            tags: ["Clay & kilns", "How to"]
            draft: false
            ---

            Text.
            """)
    }

    @Test("A site whose posts have tags gets the page of each tag")
    func tagPages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let blog = root.appendingPathComponent("src/content/blog")
        try FileManager.default.createDirectory(at: blog, withIntermediateDirectories: true)
        try Data("---\ntitle: A\n---\n".utf8).write(to: blog.appendingPathComponent("a.md"))
        #expect(!SitePageSets.neededSets(sourceDirectory: root, among: ["tags"]).contains("tags"))
        try Data("---\ntitle: B\ntags: [\"Clay\"]\n---\n".utf8).write(to: blog.appendingPathComponent("b.md"))
        #expect(SitePageSets.neededSets(sourceDirectory: root, among: ["tags"]).contains("tags"))
    }

    @Test("The main picture is the first one of the post, unless the text has it already")
    func mainPicture() async throws {
        let main = Self.meta("_thumbnail_id", "7")
        let items = try await Self.items(Self.file(
            Self.item("https://old.example/a", more: main)
                + Self.item("https://old.example/b", text: #"<img src="https://old.example/u/pot-300x200.jpg">"#, more: main)
                + Self.item("https://old.example/c", text: "", more: main)
                + Self.item("https://old.example/d", more: main + "<wp:post_password>x</wp:post_password>")
                + Self.item("https://old.example/e", type: "page", more: main)
                + Self.item("https://old.example/f", more: Self.meta("_thumbnail_id", "99"))
                + Self.picture(id: 7, "https://old.example/u/pot-scaled.jpg", words: "A [blue] pot")))
        #expect(items[0].markdown == "![A \\[blue\\] pot](https://old.example/u/pot-scaled.jpg)\n\nText.")
        #expect(items[0].images == ["https://old.example/u/pot-scaled.jpg"])
        #expect(items[1].images == ["https://old.example/u/pot-300x200.jpg"])
        #expect(items[2].markdown == "![A \\[blue\\] pot](https://old.example/u/pot-scaled.jpg)")
        #expect(items[3].images.isEmpty && items[3].markdown == "Text.")
        #expect(items[4].images.isEmpty)
        #expect(items[5].markdown == "Text.")
    }

    @Test("A WordPress gallery brings its pictures")
    func gallery() async throws {
        let items = try await Self.items(Self.file(
            Self.item("https://old.example/a", text: #"Look: [gallery size="large" ids="1, 2,3"]"#)
                + Self.picture(id: 1, "https://old.example/1.jpg?a=1&b=2", words: #"6" pot"#) + Self.picture(id: 3, "https://old.example/3.jpg")))
        #expect(items[0].markdown == """
            Look: \n\n<p><img src="https://old.example/1.jpg?a=1&amp;b=2" alt="6&quot; pot"></p>\
            <p><img src="https://old.example/3.jpg" alt=""></p>\n\n
            """)
    }

    @Test("The home page of the old site becomes the one of the new site", arguments: [
        ("https://old.example/", "Harbor Lane"), ("https://old.example", "Harbor Lane"), ("/home", "Harbor Lane"),
    ])
    func homePage(link: String, title: String) async throws {
        let items = try await Self.items(Self.file(
            Self.item("/about", type: "page", title: "About") + Self.item(link, type: "page", title: "Home", text: "# Pots\n\nFor you.\n\n# Visit")))
        #expect(items.map(\.isHomePage) == [false, true])
        #expect(items[0].sourceURL == "https://old.example/about")
        let home = Self.emission(items[1])
        #expect(home.relativePath == "src/pages/index.md")
        #expect(home.contents == """
            ---
            layout: ../layouts/BaseLayout.astro
            title: "\(title)"
            ---

            # Pots

            For you.

            ## Visit
            """)
    }

    @Test("With a page at the address of the site, a page at /home is a normal page")
    func homeIsNotAlwaysHome() async throws {
        let items = try await Self.items(Self.file(
            Self.item("/home", type: "page", title: "Home") + Self.item("https://old.example/", type: "page", title: "Welcome")
                + Self.item("https://old.example/?page_id=4", type: "page", title: "Plain address")))
        #expect(items.map(\.isHomePage) == [false, true, false])
        #expect(items[1].title == "Welcome")
        #expect(Self.emission(items[2]).relativePath == "src/pages/plain-address.md")
        let classified = ContentClassifier.classify(
            ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: []), now: .distantPast)
        #expect(RedirectsEmitter.entries(for: classified).isEmpty)
    }

    @Test("The home page replaces the one that a new site starts with")
    func homePageOnDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pages = root.appendingPathComponent("Source/src/pages")
        for folder in [pages, root.appendingPathComponent("Config")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("<h1>Hello, internet</h1>".utf8).write(to: pages.appendingPathComponent("index.astro"))
        let items = try await Self.items(Self.file(Self.item("/home", type: "page", title: "Home")))
        let report = try ImportTransform.run(
            resolved: ResolvedContent(items: items, homepage: nil, skippedURLs: [], problems: []), assets: [], assetsDirectory: root,
            sourceDirectory: root.appendingPathComponent("Source"), configDirectory: root.appendingPathComponent("Config"),
            now: .distantPast, onStep: { _ in })
        #expect(report.writtenPaths == ["src/pages/index.md"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: pages.path) == ["index.md"])
        #expect(report.redirects == [RedirectEntry(source: "/home/", destination: "/", code: 301)])
    }

    @Test("Two files of one site: each page once, and the posts of both blogs")
    func twoFiles() async throws {
        let about = Self.item("/about", type: "page", title: "About")
        let first = Self.file(about + Self.item("/blog/one"))
        let second = Self.file(about + Self.item("/news/two", more: Self.meta("_thumbnail_id", "7")) + Self.picture(id: 7, "https://old.example/7.jpg"))
        let items = try await Self.items(first, second)
        #expect(items.map(\.sourceURL) == ["https://old.example/about", "https://old.example/blog/one", "https://old.example/news/two"])
        #expect(items[2].images == ["https://old.example/7.jpg"])
    }

    @Test("The same page is once in the import, also when the files write its address in two ways", arguments: [
        "http://old.example", "https://www.old.example",
    ])
    func twoFilesWithTwoAddresses(other: String) async throws {
        let pages = { (site: String) in
            Self.file(Self.item(site + "/", type: "page", title: "Home") + Self.item(site + "/about", type: "page", title: "About"), link: site)
        }
        let items = try await Self.items(pages("https://old.example"), pages(other))
        #expect(items.map(\.sourceURL) == ["https://old.example/", "https://old.example/about"])
    }

    @Test("A site in a folder of its domain has its home page there")
    func homePageInAFolder() async throws {
        let items = try await Self.items(Self.file(
            Self.item("https://old.example/site/home", type: "page") + Self.item("https://old.example/site/", type: "page", title: "Welcome"),
            link: "https://old.example/site"))
        #expect(items.map(\.isHomePage) == [false, true])
        #expect(Self.emission(items[1]).relativePath == "src/pages/index.md")
    }

    @Test("Two pictures with the same name from two months are two pictures")
    func mainPictureWithTheSameName() async throws {
        let items = try await Self.items(Self.file(
            Self.item("https://old.example/a", text: #"<img src="https://old.example/u/2020/01/header.jpg">"#, more: Self.meta("_thumbnail_id", "7"))
                + Self.item("https://old.example/b", text: #"<img src="https://cdn.example/old/u/2024/02/header-300x200.jpg">"#, more: Self.meta("_thumbnail_id", "7"))
                + Self.picture(id: 7, "https://old.example/u/2024/02/header.jpg")))
        #expect(items[0].images == ["https://old.example/u/2024/02/header.jpg", "https://old.example/u/2020/01/header.jpg"])
        #expect(items[1].images == ["https://cdn.example/old/u/2024/02/header-300x200.jpg"])
    }

    @Test("A page gets its title as a heading, and a post has no second one")
    func headings() {
        let page = ImportItem(sourceURL: "https://old.example/2024", title: "2024 *best*", markdown: "## One", rung: .wxr, hint: .wpPage)
        #expect(Self.emission(page).contents.hasSuffix("---\n\n# 2024 \\*best\\*\n\n## One"))
        let post = ImportItem(
            sourceURL: "https://old.example/p", title: "P", published: .distantPast,
            markdown: "# One\n\n```\n# a comment\n```\n\n# Two", rung: .wxr, hint: .wpPost)
        #expect(Self.emission(post).contents.hasSuffix("---\n\n## One\n\n```\n# a comment\n```\n\n## Two"))
    }
}
